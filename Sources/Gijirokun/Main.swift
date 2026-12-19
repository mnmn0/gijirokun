import AVFoundation
import Foundation
import SwiftUI

@main
enum Main {
    static func main() {
        // Codex のヘルパーが先に終了しても、パイプへの書き込みでアプリごと落ちないようにする。
        signal(SIGPIPE, SIG_IGN)

        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--check" {
            // 開発用: 画面を出さずに、音声ファイルの文字起こし → 翻訳 → 要約 → Markdown を通しで試す。
            //   Gijirokun --check <音声ファイル> <ja-JP|en-US> [--summarize] [--save]
            Task { @MainActor in
                let ok = await SelfCheck.run(Array(arguments.dropFirst()))
                exit(ok ? 0 : 1)
            }
            dispatchMain()
        }
        GijirokunApp.main()
    }
}

@MainActor
enum SelfCheck {
    static func run(_ arguments: [String]) async -> Bool {
        guard arguments.count >= 2, let language = SpokenLanguage(rawValue: arguments[1]) else {
            print("使い方: Gijirokun --check <音声ファイル> <ja-JP|en-US> [--summarize] [--save]")
            return false
        }
        let url = URL(fileURLWithPath: arguments[0])
        if arguments.contains("--live") { return await runLive(url: url, language: language) }
        let collected = Collector()
        do {
            try await FileTranscriber.transcribe(
                url: url, language: language,
                onDownloadProgress: { print(String(format: "モデルを準備中 %.0f%%", $0 * 100)) },
                onEvent: { event in
                    if case .final(let start, let text) = event { collected.append(start: start, text: text) }
                })
            var session = Session(title: url.deletingPathExtension().lastPathComponent)
            session.language = language
            session.segments = collected.segments
            session.duration = try FileTranscriber.duration(of: url)
            guard session.hasTranscript else {
                print("失敗: 何も認識できませんでした")
                return false
            }

            if language.needsTranslation {
                print("翻訳モデル: \(await Translator.readiness(for: language))")
                let groups = SentenceGrouper.groups(for: session.segments)
                let translations = try await Translator().translate(groups.map(\.text), from: language)
                for (group, translation) in zip(groups, translations) {
                    guard let last = group.segmentIDs.last,
                        let index = session.segments.firstIndex(where: { $0.id == last })
                    else { continue }
                    session.segments[index].translation = translation
                }
            }

            if arguments.contains("--summarize") {
                let result = try await CodexSummarizer.summarize(
                    session: session, folderName: "動作確認", options: .init(),
                    onProgress: { print("Codex: \($0)") })
                session.summary = result.markdown
                if !result.title.isEmpty { session.title = result.title }
            }

            print(MarkdownExporter.markdown(for: session, folderName: "動作確認"))

            if arguments.contains("--save") {
                // GIJIROKUN_DATA_DIR で指定したライブラリへ保存する(画面の確認用)。
                let store = LibraryStore()
                let name = "\(session.id.uuidString).\(url.pathExtension)"
                try FileManager.default.copyItem(at: url, to: store.recordingsURL.appendingPathComponent(name))
                session.audioFileName = name
                session.folderID = (store.folders.first { $0.name == "動作確認" } ?? store.addFolder(named: "動作確認")).id
                store.add(session)
                // スライドの紐付けと、フォルダごとの書き出しも通しておく。
                try store.addSlideFile(url, to: session.id)
                store.addSlideURL(URL(string: "https://example.com/slides")!, title: "発表資料", to: session.id)
                store.saveNow()
                let exported = try MarkdownExporter.export(
                    store.sessions(in: .all),
                    folderNameFor: { store.folder($0.folderID)?.name },
                    slideURL: { store.url(for: $1, in: $0.id) },
                    named: "書き出し", into: store.rootURL)
                print("保存先: \(store.rootURL.path)\n書き出し先: \(exported.path)")
            }
            return true
        } catch {
            print("失敗: \(error.localizedDescription) (\(error))")
            return false
        }
    }

    /// 録音と同じ経路(形式変換 → m4a 保存 → 逐次認識)に、マイクの代わりにファイルの音声を流す。
    private static func runLive(url: URL, language: SpokenLanguage) async -> Bool {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("gijirokun-live-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: output) }
        let collected = Collector()
        do {
            let source = try AVAudioFile(forReading: url)
            let format = source.processingFormat
            let pipeline = try await LivePipeline(
                language: language, inputFormat: format, audioURL: output,
                onDownloadProgress: { _ in },
                onEvent: { event in
                    switch event {
                    case .volatile(let text): print("  途中: \(text)")
                    case .final(let start, let text):
                        print("確定 [\(Format.timestamp(start))] \(text)")
                        collected.append(start: start, text: text)
                    }
                },
                onLevel: { _ in },
                onFailure: { print("失敗: \($0)") })

            // マイクと同じく、実時間の速さで少しずつ渡す。
            while source.framePosition < source.length {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else { break }
                try source.read(into: buffer, frameCount: 4096)
                pipeline.process(buffer)
                try await Task.sleep(for: .seconds(Double(buffer.frameLength) / format.sampleRate))
            }
            await pipeline.finish()

            let saved = try FileTranscriber.duration(of: output)
            let original = try FileTranscriber.duration(of: url)
            print(String(format: "保存した m4a: %.1f 秒(元の音声: %.1f 秒)", saved, original))
            return !collected.segments.isEmpty && abs(saved - original) < 1
        } catch {
            print("失敗: \(error.localizedDescription) (\(error))")
            return false
        }
    }

    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [TranscriptSegment] = []
        func append(start: TimeInterval, text: String) {
            lock.withLock { stored.append(TranscriptSegment(start: start, text: text)) }
        }
        var segments: [TranscriptSegment] { lock.withLock { stored } }
    }
}
