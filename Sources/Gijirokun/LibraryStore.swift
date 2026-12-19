import Foundation
import Observation

enum SidebarItem: Hashable {
    case all
    case unfiled
    case folder(UUID)
}

/// セッションとフォルダの保存先。
/// `~/Library/Application Support/Gijirokun/` に library.json と録音ファイルを置く。
@MainActor
@Observable
final class LibraryStore {
    private(set) var library = Library()
    /// 読み込み・保存で問題が起きたときの説明。
    var problem: String?
    /// 保存データを読めず、空のライブラリで始めた状態か。この間はバックアップしない。
    private(set) var loadFailed = false
    /// 保存できたときに呼ぶ。引数は、録音・補正・要約などの区切りでの保存かどうか。
    @ObservationIgnored var onSave: ((_ milestone: Bool) -> Void)?

    let rootURL: URL
    var recordingsURL: URL { rootURL.appendingPathComponent("Recordings", isDirectory: true) }
    private var attachmentsURL: URL {
        rootURL.appendingPathComponent(LibraryBackup.attachmentsDirectoryName, isDirectory: true)
    }
    private var libraryURL: URL { rootURL.appendingPathComponent(LibraryBackup.libraryFileName) }

    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init(rootURL: URL? = nil) {
        if let rootURL {
            self.rootURL = rootURL
        } else if let override = ProcessInfo.processInfo.environment["GIJIROKUN_DATA_DIR"], !override.isEmpty {
            // 開発用: 本番のライブラリに触れずに試せるよう、保存先を差し替えられる。
            self.rootURL = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            self.rootURL = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Gijirokun", isDirectory: true)
        }
        load()
    }

    // MARK: - 読み書き

    private func load() {
        let fm = FileManager.default
        try? fm.createDirectory(at: recordingsURL, withIntermediateDirectories: true)
        guard fm.fileExists(atPath: libraryURL.path) else { return }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            library = try decoder.decode(Library.self, from: Data(contentsOf: libraryURL))
        } catch {
            // 読めないファイルを上書きして失わないよう、別名で残しておく。
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let backup = rootURL.appendingPathComponent("library.unreadable-\(stamp).json")
            try? fm.moveItem(at: libraryURL, to: backup)
            loadFailed = true
            problem = "保存データを読み込めませんでした。元のファイルは \(backup.lastPathComponent) として残しています。(\(error.localizedDescription))"
        }
    }

    /// ディスクの内容で読み直す(バックアップからの復元のあとに使う)。
    func reload() {
        saveTask?.cancel()
        saveTask = nil
        library = Library()
        problem = nil
        loadFailed = false
        load()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.save(milestone: false)
        }
    }

    /// すぐ保存する。録音の終了や要約の完了など、区切りで呼ぶ。
    func saveNow() {
        save(milestone: true)
    }

    private func save(milestone: Bool) {
        saveTask?.cancel()
        saveTask = nil
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
            try encoder.encode(library).write(to: libraryURL, options: .atomic)
            onSave?(milestone)
        } catch {
            problem = "保存に失敗しました: \(error.localizedDescription)"
        }
    }

    // MARK: - 参照

    var folders: [SessionFolder] {
        library.folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func folder(_ id: UUID?) -> SessionFolder? {
        guard let id else { return nil }
        return library.folders.first { $0.id == id }
    }

    func session(_ id: UUID?) -> Session? {
        guard let id else { return nil }
        return library.sessions.first { $0.id == id }
    }

    /// サイドバーの選択と検索語に合うセッション(新しい順)。
    func sessions(in item: SidebarItem, matching search: String = "") -> [Session] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return library.sessions
            .filter { session in
                switch item {
                case .all: true
                case .unfiled: folder(session.folderID) == nil
                case .folder(let id): session.folderID == id
                }
            }
            .filter { session in
                guard !query.isEmpty else { return true }
                return session.title.localizedCaseInsensitiveContains(query)
                    || session.speaker.localizedCaseInsensitiveContains(query)
                    || session.summary.localizedCaseInsensitiveContains(query)
                    || session.segments.contains {
                        $0.text.localizedCaseInsensitiveContains(query)
                            || ($0.translation?.localizedCaseInsensitiveContains(query) ?? false)
                    }
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    func count(in item: SidebarItem) -> Int {
        sessions(in: item).count
    }

    func audioURL(for session: Session) -> URL? {
        guard let name = session.audioFileName else { return nil }
        let url = recordingsURL.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: - スライド

    func attachmentsURL(for sessionID: UUID) -> URL {
        attachmentsURL.appendingPathComponent(sessionID.uuidString, isDirectory: true)
    }

    /// スライドを開くための URL。ファイルが見つからなければ nil。
    func url(for slide: SlideAttachment, in sessionID: UUID) -> URL? {
        switch slide.kind {
        case .url:
            return URL(string: slide.location)
        case .file:
            let url = attachmentsURL(for: sessionID).appendingPathComponent(slide.location)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
    }

    /// ファイルをライブラリへコピーして紐付ける。
    func addSlideFile(_ source: URL, to sessionID: UUID) throws {
        let fm = FileManager.default
        let directory = attachmentsURL(for: sessionID)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let ext = source.pathExtension
        let base = source.deletingPathExtension().lastPathComponent
        var name = source.lastPathComponent
        var number = 2
        while fm.fileExists(atPath: directory.appendingPathComponent(name).path) {
            name = ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
            number += 1
        }
        try fm.copyItem(at: source, to: directory.appendingPathComponent(name))
        update(sessionID) {
            $0.slides.append(SlideAttachment(kind: .file, title: source.lastPathComponent, location: name))
        }
    }

    func addSlideURL(_ url: URL, title: String, to sessionID: UUID) {
        update(sessionID) {
            $0.slides.append(SlideAttachment(kind: .url, title: title, location: url.absoluteString))
        }
    }

    /// 紐付けを外す。取り込んだファイルはゴミ箱へ移す。
    func removeSlide(_ slideID: UUID, from sessionID: UUID) {
        guard let slide = session(sessionID)?.slides.first(where: { $0.id == slideID }) else { return }
        if slide.kind == .file, let url = url(for: slide, in: sessionID) {
            try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
        update(sessionID) { $0.slides.removeAll { $0.id == slideID } }
    }

    /// 録音ファイルを完全に消し(ゴミ箱には入れない)、セッションから外す。消せたら true。
    @discardableResult
    func discardAudio(for sessionID: UUID) -> Bool {
        guard let session = session(sessionID), let url = audioURL(for: session) else { return false }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            return false
        }
        update(sessionID) { $0.audioFileName = nil }
        return true
    }

    // MARK: - セッション

    func add(_ session: Session) {
        library.sessions.append(session)
        scheduleSave()
    }

    func update(_ id: UUID, _ change: (inout Session) -> Void) {
        guard let index = library.sessions.firstIndex(where: { $0.id == id }) else { return }
        change(&library.sessions[index])
        scheduleSave()
    }

    func move(sessionID: UUID, to folderID: UUID?) {
        update(sessionID) { $0.folderID = folderID }
    }

    /// セッションを消す。録音ファイルと取り込んだスライドはゴミ箱へ移す。
    func deleteSession(_ id: UUID) {
        guard let session = session(id) else { return }
        let attachments = attachmentsURL(for: id)
        if FileManager.default.fileExists(atPath: attachments.path) {
            try? FileManager.default.trashItem(at: attachments, resultingItemURL: nil)
        }
        if let name = session.audioFileName {
            let url = recordingsURL.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
        }
        library.sessions.removeAll { $0.id == id }
        scheduleSave()
    }

    // MARK: - フォルダ

    @discardableResult
    func addFolder(named name: String) -> SessionFolder {
        let folder = SessionFolder(name: name)
        library.folders.append(folder)
        scheduleSave()
        return folder
    }

    func renameFolder(_ id: UUID, to name: String) {
        guard let index = library.folders.firstIndex(where: { $0.id == id }) else { return }
        library.folders[index].name = name
        scheduleSave()
    }

    /// フォルダを消す。中のセッションは「未分類」へ戻す。
    func deleteFolder(_ id: UUID) {
        for index in library.sessions.indices where library.sessions[index].folderID == id {
            library.sessions[index].folderID = nil
        }
        library.folders.removeAll { $0.id == id }
        scheduleSave()
    }
}
