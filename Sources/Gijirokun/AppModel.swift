import AppKit
import Observation
import SwiftUI
import Translation
import UniformTypeIdentifiers

enum SettingsKey {
    /// 録音・取り込みで使う言語。
    static let language = "language"
    static let autoTranslate = "autoTranslate"
    static let autoSummarize = "autoSummarize"
    static let autoCorrect = "autoCorrect"
    /// 文字起こしが済んだら録音ファイルを消すか(既定は消す)。
    static let discardAudio = "discardAudio"
    static let codexModel = "codexModel"
    static let nodePath = "nodePath"
    static let extraInstructions = "extraInstructions"
    /// ライブラリを自動でバックアップするか(既定はしない)。
    static let backupEnabled = "backupEnabled"
    /// バックアップの保存先。空なら iCloud Drive の「ぎじろくん」フォルダ。
    static let backupFolder = "backupFolder"
    static let backupLastAt = "backupLastAt"
}

struct AlertMessage: Identifiable {
    let id = UUID()
    var title: String
    var detail: String
}

/// フォルダ名の入力中の状態。`id` が nil なら新規作成。
struct FolderEditor: Equatable {
    var id: UUID?
    var name: String
}

/// 画面全体の状態と、録音・文字起こし・翻訳・要約の進行役。
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let store = LibraryStore()
    let player = AudioPlayerModel()
    @ObservationIgnored private(set) lazy var backup = BackupController(store: store)

    var sidebarSelection: SidebarItem = .all
    var selectedSessionID: UUID?
    var searchText = ""
    var alert: AlertMessage?
    var folderEditor: FolderEditor?

    // 録音
    enum RecordingPhase { case idle, preparing, recording, finishing }
    private(set) var recordingPhase: RecordingPhase = .idle
    private(set) var recordingSessionID: UUID?
    private(set) var recordingStartedAt: Date?
    private(set) var volatileText = ""
    private(set) var inputLevel: Float = 0
    /// 音声認識モデルをダウンロードしている間だけ値が入る。
    private(set) var modelDownloadProgress: Double?

    // セッションごとの処理
    private(set) var summarizing: [UUID: String] = [:]
    private(set) var correcting: [UUID: String] = [:]
    private(set) var transcribing: [UUID: Double] = [:]
    private(set) var translating: Set<UUID> = []
    /// 値が入ると、翻訳モデルのダウンロード確認をシステムが表示する。
    var translationDownload: TranslationSession.Configuration?

    @ObservationIgnored private let recorder = LiveRecorder()
    @ObservationIgnored private let translator = Translator()
    @ObservationIgnored private var eventContinuation: AsyncStream<TranscriptEvent>.Continuation?
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var summaryTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var correctionTasks: [UUID: Task<Void, Never>] = [:]
    /// 補正を Codex へ依頼する 1 回あたりの文字数。
    @ObservationIgnored var correctionChunkCharacters = TranscriptCorrector.defaultChunkCharacters
    @ObservationIgnored private var transcriptionTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var translationTasks: [UUID: Task<Void, Never>] = [:]
    /// 翻訳中に新しい区切りが届いたら、終わったあとでもう一度回す。
    @ObservationIgnored private var translationRerun: [UUID: Bool] = [:]
    @ObservationIgnored private var translationWaitingForDownload: UUID?
    /// 自動翻訳を諦めた言語(ダウンロードを断った・非対応)。何度も確認を出さないため。
    @ObservationIgnored private var translationGivenUp: Set<SpokenLanguage> = []

    init() {
        if let problem = store.problem {
            alert = AlertMessage(title: "保存データの読み込み", detail: problem)
        }
        store.onSave = { [weak self] milestone in self?.backup.noteSaved(milestone: milestone) }
        backup.onFailure = { [weak self] message in
            self?.alert = AlertMessage(
                title: "バックアップできませんでした",
                detail: "\(message)\n保存先は「設定」の「バックアップ」で確認できます。ライブラリ本体はこの Mac に保存されています。")
        }
    }

    /// 録音も、文字起こし・翻訳・補正・要約も動いていないか。
    var isIdle: Bool {
        recordingPhase == .idle && transcribing.isEmpty && translating.isEmpty && summarizing.isEmpty
            && correcting.isEmpty
    }

    /// バックアップの世代でライブラリを置き換える。成功したら、よけた元ファイルの名前を知らせる。
    func restoreBackup(_ generation: LibraryBackup.Generation) {
        guard isIdle else {
            alert = AlertMessage(title: "復元できません", detail: "録音や要約などの処理が終わってから、もう一度お試しください。")
            return
        }
        player.stop()
        do {
            let setAside = try backup.restore(generation)
            if store.session(selectedSessionID) == nil { selectedSessionID = nil }
            if case .folder(let id) = sidebarSelection, store.folder(id) == nil { sidebarSelection = .all }
            let kept = setAside.map { "復元前の内容は、ライブラリのフォルダに \($0) として残しています。" } ?? ""
            alert = AlertMessage(
                title: "バックアップから復元しました",
                detail: "\(Format.dateTime(generation.date)) の控えに戻しました。\(kept)")
        } catch {
            present("バックアップから復元できませんでした", error)
        }
    }

    // MARK: - 設定

    private var defaults: UserDefaults { .standard }

    var language: SpokenLanguage {
        SpokenLanguage(rawValue: defaults.string(forKey: SettingsKey.language) ?? "") ?? .japanese
    }
    private var autoTranslate: Bool { defaults.object(forKey: SettingsKey.autoTranslate) as? Bool ?? true }
    private var autoSummarize: Bool { defaults.bool(forKey: SettingsKey.autoSummarize) }
    private var autoCorrect: Bool { defaults.bool(forKey: SettingsKey.autoCorrect) }
    private var discardAudio: Bool { defaults.object(forKey: SettingsKey.discardAudio) as? Bool ?? true }
    private var codexOptions: CodexSummarizer.Options {
        CodexSummarizer.Options(
            model: defaults.string(forKey: SettingsKey.codexModel) ?? "",
            extraInstructions: defaults.string(forKey: SettingsKey.extraInstructions) ?? "",
            nodePath: defaults.string(forKey: SettingsKey.nodePath) ?? "")
    }

    func present(_ title: String, _ error: Error) {
        alert = AlertMessage(title: title, detail: error.localizedDescription)
    }

    func title(for item: SidebarItem) -> String {
        switch item {
        case .all: "すべてのセッション"
        case .unfiled: "未分類"
        case .folder(let id): store.folder(id)?.name ?? "フォルダ"
        }
    }

    // MARK: - 録音

    func isRecording(_ id: UUID) -> Bool { recordingSessionID == id }

    /// 開発用(--render-list): 録音せずに、一覧の「録音中」の見た目だけを出す。
    func debugMarkRecording(_ id: UUID?) { recordingSessionID = id }

    /// 開発用(--render-detail): Codex を呼ばずに、「要約中」の見た目だけを出す。
    func debugMarkSummarizing(_ id: UUID, _ status: String?) { summarizing[id] = status }

    func toggleRecording() {
        switch recordingPhase {
        case .idle: startRecording()
        case .recording: Task { await stopRecording() }
        case .preparing, .finishing: break
        }
    }

    func startRecording() {
        guard recordingPhase == .idle else { return }

        var session = Session(title: "セッション \(Format.shortDateTime(Date()))")
        session.language = language
        if case .folder(let folderID) = sidebarSelection { session.folderID = folderID }
        let audioName = "\(session.id.uuidString).m4a"
        session.audioFileName = audioName
        let id = session.id
        let audioURL = store.recordingsURL.appendingPathComponent(audioName)

        player.stop()
        store.add(session)
        searchText = ""
        selectedSessionID = id
        recordingPhase = .preparing
        recordingSessionID = id
        volatileText = ""

        let (events, continuation) = AsyncStream<TranscriptEvent>.makeStream()
        eventContinuation = continuation
        eventTask = Task { [weak self] in
            for await event in events { self?.handle(event, for: id) }
        }

        Task {
            do {
                try await recorder.start(
                    language: session.language,
                    audioURL: audioURL,
                    onDownloadProgress: { progress in
                        Task { @MainActor in self.modelDownloadProgress = progress }
                    },
                    onEvent: { continuation.yield($0) },
                    onLevel: { level in
                        Task { @MainActor in self.inputLevel = level }
                    },
                    onFailure: { error in
                        Task { @MainActor in self.present("文字起こしが止まりました", error) }
                    })
                modelDownloadProgress = nil
                recordingStartedAt = Date()
                recordingPhase = .recording
            } catch {
                continuation.finish()
                // 何も録れていないので、作りかけのセッションと空のファイルは片付ける。
                try? FileManager.default.removeItem(at: audioURL)
                store.update(id) { $0.audioFileName = nil }
                store.deleteSession(id)
                if selectedSessionID == id { selectedSessionID = nil }
                resetRecordingState()
                present("録音を開始できませんでした", error)
            }
        }
    }

    func stopRecording() async {
        guard recordingPhase == .recording, let id = recordingSessionID else { return }
        recordingPhase = .finishing
        let duration = Date().timeIntervalSince(recordingStartedAt ?? Date())

        await recorder.stop()
        eventContinuation?.finish()
        await eventTask?.value

        store.update(id) { $0.duration = duration }
        resetRecordingState()
        store.saveNow()
        afterTranscription(id)
    }

    private func resetRecordingState() {
        eventContinuation = nil
        eventTask = nil
        recordingPhase = .idle
        recordingSessionID = nil
        recordingStartedAt = nil
        volatileText = ""
        inputLevel = 0
        modelDownloadProgress = nil
    }

    private func handle(_ event: TranscriptEvent, for id: UUID) {
        switch event {
        case .volatile(let text):
            volatileText = text
        case .final(let start, let text):
            volatileText = ""
            store.update(id) { $0.segments.append(TranscriptSegment(start: start, text: text)) }
            if autoTranslate { translate(id, includeIncomplete: false, automatic: true) }
        }
    }

    /// 文字起こしが出そろったあとの自動処理。
    private func afterTranscription(_ id: UUID) {
        // 何も認識できなかったときは、言語を変えてやり直せるよう録音を残す。
        guard let session = store.session(id), session.hasTranscript else { return }
        if discardAudio {
            if let url = store.audioURL(for: session), player.loadedURL == url { player.stop() }
            store.discardAudio(for: id)
        }
        if autoCorrect {
            // 補正が済んでから、直した本文で翻訳と要約をする。
            correctTranscript(id, thenContinue: true)
        } else {
            continueAfterCorrection(id)
        }
    }

    private func continueAfterCorrection(_ id: UUID) {
        if autoTranslate { translate(id, automatic: true) }
        if autoSummarize { summarize(id) }
    }

    // MARK: - 文字起こしの補正

    /// Codex に誤認識を文脈から直させる。補正前の本文は残すので、あとで戻せる。
    /// - Parameter thenContinue: 終わったら自動の翻訳・要約へ進むか(録音・取り込み直後の自動処理用)。
    func correctTranscript(_ id: UUID, thenContinue: Bool = false) {
        guard let session = store.session(id), session.hasTranscript, correcting[id] == nil,
            !isRecording(id), transcribing[id] == nil
        else { return }
        let folderName = store.folder(session.folderID)?.name
        let options = codexOptions
        let chunkCharacters = correctionChunkCharacters

        // 固有名詞の手がかり: 既にある要約と、紐付けた PDF スライドの文字。
        var reference = SlideTextExtractor.text(
            from: session.slides.compactMap { store.url(for: $0, in: id) },
            limit: SlideTextExtractor.correctionLimit)
        if !session.summary.isEmpty {
            reference = "【これまでの要約】\n\(String(session.summary.prefix(2000)))\n\n" + reference
        }
        correcting[id] = "Codex を起動しています…"

        correctionTasks[id] = Task {
            var failure: Error?
            var changed = false
            do {
                try await TranscriptCorrector.correct(
                    session: session, folderName: folderName, reference: reference, options: options,
                    chunkCharacters: chunkCharacters,
                    onChunk: { corrections, done, total in
                        await MainActor.run {
                            guard !Task.isCancelled, self.correcting[id] != nil else { return }
                            if self.apply(corrections, to: id) { changed = true }
                            self.correcting[id] = "\(done)/\(total) まで完了"
                        }
                    })
            } catch {
                failure = error
            }
            guard !Task.isCancelled else { return }
            correcting[id] = nil
            correctionTasks[id] = nil
            store.saveNow()
            if let failure { present("文字起こしを補正できませんでした", failure) }

            // 本文が変わったら、日本語訳も作り直す。
            let hasTranslations = store.session(id)?.segments.contains { $0.translation != nil } ?? false
            if changed, hasTranslations { translate(id, redo: true, automatic: thenContinue) }
            if thenContinue { continueAfterCorrection(id) }
        }
    }

    /// 補正結果を書き込む。1 つでも本文が変わったら true。
    private func apply(_ corrections: [TranscriptCorrector.Correction], to id: UUID) -> Bool {
        var changed = false
        store.update(id) { session in
            for correction in corrections {
                guard let index = session.segments.firstIndex(where: { $0.id == correction.segmentID }) else { continue }
                let original = session.segments[index].originalText ?? session.segments[index].text
                if correction.text == original {
                    // 直す所がなかった区切りは、未補正の状態へ戻す。
                    if session.segments[index].originalText != nil {
                        session.segments[index].text = original
                        session.segments[index].originalText = nil
                        changed = true
                    }
                } else if session.segments[index].text != correction.text {
                    session.segments[index].originalText = original
                    session.segments[index].text = correction.text
                    changed = true
                }
            }
        }
        return changed
    }

    func cancelCorrection(_ id: UUID) {
        correctionTasks[id]?.cancel()
        correctionTasks[id] = nil
        correcting[id] = nil
        store.saveNow()
    }

    /// 補正を取り消し、音声認識の結果そのままに戻す。
    func revertCorrection(_ id: UUID) {
        guard let session = store.session(id), session.hasCorrections, correcting[id] == nil else { return }
        store.update(id) { session in
            for index in session.segments.indices {
                if let original = session.segments[index].originalText {
                    session.segments[index].text = original
                    session.segments[index].originalText = nil
                }
            }
        }
        store.saveNow()
        if session.segments.contains(where: { $0.translation != nil }) { translate(id, redo: true) }
    }

    // MARK: - 音声ファイルの取り込みと文字起こしのやり直し

    func importAudioFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "文字起こしする音声ファイルを選んでください(\(language.displayName)として認識します)"
        panel.prompt = "取り込む"
        guard panel.runModal() == .OK else { return }
        importAudio(panel.urls, language: language)
    }

    /// 音声ファイルをライブラリへコピーし、文字起こしを始める。作ったセッションの ID を返す。
    @discardableResult
    func importAudio(_ sources: [URL], language: SpokenLanguage) -> [UUID] {
        var imported: [UUID] = []
        for source in sources {
            var session = Session(title: source.deletingPathExtension().lastPathComponent)
            session.titleIsAuto = false
            session.language = language
            if case .folder(let folderID) = sidebarSelection { session.folderID = folderID }
            let name = "\(session.id.uuidString).\(source.pathExtension.isEmpty ? "m4a" : source.pathExtension)"
            let destination = store.recordingsURL.appendingPathComponent(name)
            do {
                try FileManager.default.copyItem(at: source, to: destination)
                session.duration = try FileTranscriber.duration(of: destination)
                if let created = try? source.resourceValues(forKeys: [.creationDateKey]).creationDate {
                    session.createdAt = created
                }
            } catch {
                try? FileManager.default.removeItem(at: destination)
                present("「\(source.lastPathComponent)」を取り込めませんでした", error)
                continue
            }
            session.audioFileName = name
            store.add(session)
            transcribe(session.id)
            imported.append(session.id)
        }
        if let last = imported.last {
            searchText = ""
            selectedSessionID = last
        }
        return imported
    }

    /// 保存してある音声から文字起こしをやり直す。`language` を渡すとその言語に切り替える。
    func transcribe(_ id: UUID, language newLanguage: SpokenLanguage? = nil) {
        guard let session = store.session(id), let url = store.audioURL(for: session),
            transcribing[id] == nil, !isRecording(id)
        else { return }

        cancelTranslation(id)
        cancelCorrection(id)
        store.update(id) {
            if let newLanguage { $0.language = newLanguage }
            $0.segments = []
        }
        let language = newLanguage ?? session.language
        let total = max(session.duration, 1)
        transcribing[id] = 0

        let (events, continuation) = AsyncStream<TranscriptEvent>.makeStream()
        transcriptionTasks[id] = Task {
            let consumer = Task {
                for await event in events {
                    guard case .final(let start, let text) = event else { continue }
                    store.update(id) { $0.segments.append(TranscriptSegment(start: start, text: text)) }
                    if transcribing[id] != nil { transcribing[id] = min(1, start / total) }
                }
            }
            var failure: Error?
            do {
                try await FileTranscriber.transcribe(
                    url: url, language: language,
                    onDownloadProgress: { _ in },
                    onEvent: { continuation.yield($0) })
            } catch {
                failure = error
            }
            continuation.finish()
            await consumer.value

            guard !Task.isCancelled else { return }
            transcribing[id] = nil
            transcriptionTasks[id] = nil
            store.saveNow()
            if let failure {
                present("文字起こしに失敗しました", failure)
            } else {
                afterTranscription(id)
            }
        }
    }

    func cancelTranscription(_ id: UUID) {
        transcriptionTasks[id]?.cancel()
        transcriptionTasks[id] = nil
        transcribing[id] = nil
    }

    // MARK: - 日本語訳

    /// まだ訳していない文を日本語へ訳す。
    /// - Parameters:
    ///   - includeIncomplete: 文末に達していない末尾も訳すか(録音中は false)。
    ///   - redo: 既存の訳を捨てて最初から訳し直すか。
    ///   - automatic: 自動処理から呼ばれたか。false なら、一度断ったダウンロード確認も出し直す。
    func translate(_ id: UUID, includeIncomplete: Bool = true, redo: Bool = false, automatic: Bool = false) {
        guard let session = store.session(id), session.language.needsTranslation, session.hasTranscript else { return }
        if automatic {
            guard !translationGivenUp.contains(session.language) else { return }
        } else {
            translationGivenUp.remove(session.language)
        }

        if redo {
            cancelTranslation(id)
            store.update(id) { session in
                for index in session.segments.indices { session.segments[index].translation = nil }
            }
        }
        if translationTasks[id] != nil {
            translationRerun[id] = includeIncomplete || (translationRerun[id] ?? false)
            return
        }

        translating.insert(id)
        translationTasks[id] = Task {
            await runTranslation(id, includeIncomplete: includeIncomplete, automatic: automatic)
            guard !Task.isCancelled else { return }
            translationTasks[id] = nil
            translating.remove(id)
            if let again = translationRerun.removeValue(forKey: id) {
                translate(id, includeIncomplete: again, automatic: automatic)
            }
        }
    }

    private func cancelTranslation(_ id: UUID) {
        translationTasks[id]?.cancel()
        translationTasks[id] = nil
        translationRerun[id] = nil
        translating.remove(id)
    }

    private func runTranslation(_ id: UUID, includeIncomplete: Bool, automatic: Bool) async {
        guard let session = store.session(id) else { return }
        let language = session.language

        switch await Translator.readiness(for: language) {
        case .ready:
            break
        case .needsDownload:
            // モデルの入手はシステムの確認画面に任せ、終わったら翻訳を再開する。
            if translationDownload == nil {
                translationWaitingForDownload = id
                translationDownload = TranslationSession.Configuration(
                    source: Translator.source(for: language), target: Translator.target)
            }
            return
        case .unsupported:
            translationGivenUp.insert(language)
            present("日本語訳を作れません", TranslatorError.unsupported(language))
            return
        }

        let translated = Dictionary(uniqueKeysWithValues: session.segments.map { ($0.id, $0.translation != nil) })
        let pending = SentenceGrouper.groups(for: session.segments, includeIncomplete: includeIncomplete)
            .filter { group in group.segmentIDs.last.map { translated[$0] == false } ?? false }

        var index = 0
        while index < pending.count {
            let batch = Array(pending[index..<min(index + 16, pending.count)])
            index += batch.count
            do {
                let texts = try await translator.translate(batch.map(\.text), from: language)
                guard !Task.isCancelled else { return }
                store.update(id) { session in
                    for (group, text) in zip(batch, texts) {
                        guard let last = group.segmentIDs.last,
                            let position = session.segments.firstIndex(where: { $0.id == last })
                        else { continue }
                        session.segments[position].translation = text
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                if automatic { translationGivenUp.insert(language) }
                present("日本語訳に失敗しました", error)
                return
            }
        }
    }

    /// 翻訳モデルのダウンロード確認(システムの画面)を出し、済んだら翻訳を再開する。
    func completeTranslationDownload(using session: TranslationSession) async {
        var failure: Error?
        do { try await session.prepareTranslation() } catch { failure = error }
        translationDownload = nil

        guard let id = translationWaitingForDownload else { return }
        translationWaitingForDownload = nil
        guard let language = store.session(id)?.language else { return }
        if await Translator.readiness(for: language) == .ready {
            translate(id)
        } else {
            translationGivenUp.insert(language)
            if let failure { present("翻訳モデルを用意できませんでした", failure) }
        }
    }

    // MARK: - 要約

    func summarize(_ id: UUID) {
        guard let session = store.session(id), session.hasTranscript, summarizing[id] == nil,
            correcting[id] == nil
        else { return }
        let folderName = store.folder(session.folderID)?.name
        let options = codexOptions
        // 紐付けた PDF スライドの文字も、内容の資料として渡す。
        let slideURLs = session.slides.compactMap { store.url(for: $0, in: id) }
            .filter { $0.isFileURL && $0.pathExtension.lowercased() == "pdf" }
        summarizing[id] = slideURLs.isEmpty ? "Codex を起動しています…" : "スライドを読んでいます…"

        summaryTasks[id] = Task {
            var failure: Error?
            do {
                // ページ数の多い PDF でも画面を止めないよう、読み取りは裏で行う。
                let slideText = await Task.detached {
                    SlideTextExtractor.text(
                        from: slideURLs, limit: SlideTextExtractor.summaryLimit, pageMarkers: true)
                }.value
                guard !Task.isCancelled else { return }
                summarizing[id] = "Codex を起動しています…"
                let result = try await CodexSummarizer.summarize(
                    session: session, folderName: folderName, slideText: slideText, options: options,
                    onProgress: { text in
                        Task { @MainActor in
                            if self.summarizing[id] != nil { self.summarizing[id] = Self.progressLine(text) }
                        }
                    })
                guard !Task.isCancelled else { return }
                store.update(id) {
                    $0.summary = result.markdown
                    $0.summarizedAt = Date()
                    if $0.titleIsAuto, !result.title.isEmpty { $0.title = result.title }
                }
                store.saveNow()
            } catch {
                failure = error
            }
            guard !Task.isCancelled else { return }
            summarizing[id] = nil
            summaryTasks[id] = nil
            if let failure { present("要約できませんでした", failure) }
        }
    }

    func cancelSummary(_ id: UUID) {
        summaryTasks[id]?.cancel()
        summaryTasks[id] = nil
        summarizing[id] = nil
    }

    /// Codex の途中経過(Markdown)から 1 行だけ取り出す。
    private static func progressLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let plain = line.replacingOccurrences(of: "*", with: "").trimmingCharacters(in: .whitespaces)
        return plain.count > 60 ? String(plain.prefix(60)) + "…" : plain
    }

    // MARK: - 削除

    func deleteSession(_ id: UUID) {
        guard !isRecording(id), let session = store.session(id) else { return }
        cancelSummary(id)
        cancelCorrection(id)
        cancelTranscription(id)
        cancelTranslation(id)
        if let url = store.audioURL(for: session), player.loadedURL == url { player.stop() }
        store.deleteSession(id)
        if selectedSessionID == id { selectedSessionID = nil }
    }

    func deleteFolder(_ id: UUID) {
        store.deleteFolder(id)
        if sidebarSelection == .folder(id) { sidebarSelection = .all }
    }

    // MARK: - Markdown 書き出し

    func exportSession(_ id: UUID) {
        guard let session = store.session(id) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = MarkdownExporter.fileName(for: session)
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try MarkdownExporter.markdown(
                for: session, folderName: store.folder(session.folderID)?.name,
                slideLink: { self.store.url(for: $0, in: id)?.absoluteString }
            ).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            present("書き出せませんでした", error)
        }
    }

    /// サイドバーの項目(フォルダなど)に入っているセッションをまとめて書き出す。
    func exportAll(in item: SidebarItem) {
        let sessions = store.sessions(in: item)
        guard !sessions.isEmpty else {
            alert = AlertMessage(title: "書き出すセッションがありません", detail: "「\(title(for: item))」は空です。")
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "「\(title(for: item))」の \(sessions.count) 件を Markdown で書き出す場所を選んでください"
        panel.prompt = "ここに書き出す"
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        do {
            let directory = try MarkdownExporter.export(
                sessions,
                folderNameFor: { self.store.folder($0.folderID)?.name },
                slideURL: { self.store.url(for: $1, in: $0.id) },
                named: title(for: item), into: parent)
            NSWorkspace.shared.activateFileViewerSelecting([directory])
        } catch {
            present("書き出せませんでした", error)
        }
    }

    // MARK: - スライド

    func addSlideFiles(to id: UUID) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .presentation, .image]
        panel.allowsMultipleSelection = true
        panel.message = "このセッションに紐付けるスライドを選んでください(ライブラリへコピーします)"
        panel.prompt = "紐付ける"
        guard panel.runModal() == .OK else { return }
        for source in panel.urls {
            do {
                try store.addSlideFile(source, to: id)
            } catch {
                present("「\(source.lastPathComponent)」を紐付けられませんでした", error)
            }
        }
    }

    /// URL を紐付ける。http(s) の URL として読めなければ false。
    @discardableResult
    func addSlideURL(_ text: String, title: String, to id: UUID) -> Bool {
        var string = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !string.isEmpty, !string.contains("://") { string = "https://" + string }
        guard let url = URL(string: string), let scheme = url.scheme?.lowercased(),
            ["http", "https"].contains(scheme), url.host() != nil
        else { return false }
        let name = title.trimmingCharacters(in: .whitespaces)
        store.addSlideURL(url, title: name.isEmpty ? (url.host() ?? string) : name, to: id)
        return true
    }

    func openSlide(_ slide: SlideAttachment, in id: UUID) {
        guard let url = store.url(for: slide, in: id) else {
            alert = AlertMessage(title: "スライドを開けません", detail: "「\(slide.title)」が見つかりません。")
            return
        }
        NSWorkspace.shared.open(url)
    }

    func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// 訳文があれば添えた、コピー用の文字起こし。
    func transcriptForCopy(_ session: Session) -> String {
        session.segments.map { segment in
            var line = "[\(Format.timestamp(segment.start))] \(segment.text)"
            if let translation = segment.translation, !translation.isEmpty { line += "\n\(translation)" }
            return line
        }.joined(separator: "\n")
    }
}
