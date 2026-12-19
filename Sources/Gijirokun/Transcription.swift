import AVFoundation
import CoreMedia
import Speech

enum TranscriptionError: LocalizedError {
    case unsupportedLanguage(SpokenLanguage)
    case noCompatibleAudioFormat
    case microphoneDenied
    case noInputDevice
    case converterUnavailable

    var errorDescription: String? {
        switch self {
        case .unsupportedLanguage(let language):
            "この Mac では\(language.displayName)の文字起こしに対応していません。"
        case .noCompatibleAudioFormat:
            "音声認識モデルが使える音声形式を取得できませんでした。"
        case .microphoneDenied:
            "マイクの使用が許可されていません。システム設定 › プライバシーとセキュリティ › マイク で「ぎじろくん」を許可してください。"
        case .noInputDevice:
            "マイク(音声入力デバイス)が見つかりません。"
        case .converterUnavailable:
            "マイクの音声を認識用の形式へ変換できませんでした。"
        }
    }
}

enum TranscriptEvent: Sendable {
    /// まだ確定していない途中経過。次のイベントで置き換わる。
    case volatile(String)
    /// 確定した一区切り。
    case final(start: TimeInterval, text: String)
}

/// 音声認識モデル(オンデバイス)の準備。
enum SpeechModel {
    /// 言語に合った認識器を作り、必要ならモデルをダウンロードする。
    static func makeTranscriber(
        language: SpokenLanguage,
        live: Bool,
        onDownloadProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> SpeechTranscriber {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: language.locale) else {
            throw TranscriptionError.unsupportedLanguage(language)
        }
        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: live ? [.volatileResults] : [],
            attributeOptions: [.audioTimeRange]
        )
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            let observation = request.progress.observe(\.fractionCompleted, options: [.initial]) { progress, _ in
                onDownloadProgress(progress.fractionCompleted)
            }
            defer { observation.invalidate() }
            try await request.downloadAndInstall()
        }
        return transcriber
    }

    /// 認識結果を順に読み出してイベントに変える。
    static func consume(
        _ transcriber: SpeechTranscriber,
        onEvent: @escaping @Sendable (TranscriptEvent) -> Void
    ) async throws {
        for try await result in transcriber.results {
            let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            if result.isFinal {
                guard !text.isEmpty else { continue }
                let start = result.range.start.seconds
                onEvent(.final(start: start.isFinite ? max(0, start) : 0, text: text))
            } else {
                onEvent(.volatile(text))
            }
        }
    }
}

/// 流れてくる音声を、保存しながら逐次文字起こしする。マイク以外の音源でも同じ経路を通せる。
final class LivePipeline: @unchecked Sendable {
    private let analyzer: SpeechAnalyzer
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let processor: TapProcessor
    private let resultsTask: Task<Void, Never>

    /// `inputFormat` の音声を受け取る準備をする。`audioURL` へ保存し、認識結果を `onEvent` へ流す。
    init(
        language: SpokenLanguage,
        inputFormat: AVAudioFormat,
        audioURL: URL,
        onDownloadProgress: @escaping @Sendable (Double) -> Void,
        onEvent: @escaping @Sendable (TranscriptEvent) -> Void,
        onLevel: @escaping @Sendable (Float) -> Void,
        onFailure: @escaping @Sendable (Error) -> Void
    ) async throws {
        let transcriber = try await SpeechModel.makeTranscriber(
            language: language, live: true, onDownloadProgress: onDownloadProgress)
        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [transcriber], considering: inputFormat)
        else { throw TranscriptionError.noCompatibleAudioFormat }
        guard let converter = AVAudioConverter(from: inputFormat, to: analyzerFormat) else {
            throw TranscriptionError.converterUnavailable
        }

        // 認識用と同じ形式(モノラル)で保存する。入力デバイスのチャンネル数に左右されない。
        let file = try AVAudioFile(
            forWriting: audioURL,
            settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: analyzerFormat.sampleRate,
                AVNumberOfChannelsKey: analyzerFormat.channelCount,
            ],
            commonFormat: analyzerFormat.commonFormat,
            interleaved: analyzerFormat.isInterleaved
        )

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        do {
            try await analyzer.prepareToAnalyze(in: analyzerFormat)
            try await analyzer.start(inputSequence: stream)
        } catch {
            file.close()
            throw error
        }

        self.analyzer = analyzer
        self.continuation = continuation
        self.processor = TapProcessor(
            converter: converter, outputFormat: analyzerFormat, file: file,
            continuation: continuation, onLevel: onLevel)
        self.resultsTask = Task {
            do {
                try await SpeechModel.consume(transcriber, onEvent: onEvent)
            } catch {
                onFailure(error)
            }
        }
    }

    /// 音声を 1 かたまり渡す。音声スレッドから呼んでよい。
    func process(_ buffer: AVAudioPCMBuffer) {
        processor.process(buffer)
    }

    /// 入力を締め、残りの認識結果が出そろうまで待つ。
    func finish() async {
        continuation.finish()
        processor.close()
        try? await analyzer.finalizeAndFinishThroughEndOfInput()
        await resultsTask.value
    }

    /// 結果を待たずに打ち切る。
    func cancel() async {
        continuation.finish()
        processor.close()
        await analyzer.cancelAndFinishNow()
        resultsTask.cancel()
    }
}

/// マイクから録音しながら文字起こしする。
final class LiveRecorder: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private var pipeline: LivePipeline?

    static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        default: false
        }
    }

    /// 録音を始める。`audioURL` へ音声を保存し、認識結果を `onEvent` へ流す。
    func start(
        language: SpokenLanguage,
        audioURL: URL,
        onDownloadProgress: @escaping @Sendable (Double) -> Void,
        onEvent: @escaping @Sendable (TranscriptEvent) -> Void,
        onLevel: @escaping @Sendable (Float) -> Void,
        onFailure: @escaping @Sendable (Error) -> Void
    ) async throws {
        guard await Self.requestMicrophoneAccess() else { throw TranscriptionError.microphoneDenied }

        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw TranscriptionError.noInputDevice
        }

        let pipeline = try await LivePipeline(
            language: language, inputFormat: inputFormat, audioURL: audioURL,
            onDownloadProgress: onDownloadProgress, onEvent: onEvent, onLevel: onLevel, onFailure: onFailure)

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { buffer, _ in
            pipeline.process(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            await pipeline.cancel()
            throw error
        }
        self.pipeline = pipeline
    }

    /// 録音を止め、残りの認識結果が出そろうまで待つ。
    func stop() async {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        await pipeline?.finish()
        pipeline = nil
    }
}

/// 音声スレッドで呼ばれる処理。形式変換・ファイル保存・認識器への受け渡しを行う。
private final class TapProcessor: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let outputFormat: AVAudioFormat
    private var file: AVAudioFile?
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let onLevel: @Sendable (Float) -> Void
    private let lock = NSLock()

    init(
        converter: AVAudioConverter, outputFormat: AVAudioFormat, file: AVAudioFile,
        continuation: AsyncStream<AnalyzerInput>.Continuation,
        onLevel: @escaping @Sendable (Float) -> Void
    ) {
        self.converter = converter
        self.outputFormat = outputFormat
        self.file = file
        self.continuation = continuation
        self.onLevel = onLevel
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        onLevel(Self.level(of: buffer))

        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }

        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, output.frameLength > 0 else { return }

        lock.lock()
        try? file?.write(from: output)
        lock.unlock()
        continuation.yield(AnalyzerInput(buffer: output))
    }

    func close() {
        lock.lock()
        file?.close()
        file = nil
        lock.unlock()
    }

    /// 0...1 の音量(メーター表示用)。
    private static func level(of buffer: AVAudioPCMBuffer) -> Float {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        let samples = UnsafeBufferPointer(start: channels[0], count: Int(buffer.frameLength))
        var sum: Float = 0
        for sample in samples { sum += sample * sample }
        let rms = (sum / Float(buffer.frameLength)).squareRoot()
        let decibels = 20 * log10(max(rms, 0.000_01))
        return min(1, max(0, (decibels + 50) / 50))
    }
}

/// 既存の音声ファイルを文字起こしする(取り込み・やり直し用)。
enum FileTranscriber {
    static func duration(of url: URL) throws -> TimeInterval {
        let file = try AVAudioFile(forReading: url)
        return Double(file.length) / file.fileFormat.sampleRate
    }

    static func transcribe(
        url: URL,
        language: SpokenLanguage,
        onDownloadProgress: @escaping @Sendable (Double) -> Void,
        onEvent: @escaping @Sendable (TranscriptEvent) -> Void
    ) async throws {
        let transcriber = try await SpeechModel.makeTranscriber(
            language: language, live: false, onDownloadProgress: onDownloadProgress)
        let file = try AVAudioFile(forReading: url)
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        try await withTaskCancellationHandler {
            async let consuming: Void = SpeechModel.consume(transcriber, onEvent: onEvent)
            do {
                if let lastSample = try await analyzer.analyzeSequence(from: file) {
                    try await analyzer.finalizeAndFinish(through: lastSample)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } catch {
                await analyzer.cancelAndFinishNow()
                _ = try? await consuming
                throw error
            }
            try await consuming
            try Task.checkCancellation()
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}
