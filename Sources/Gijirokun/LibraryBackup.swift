import Foundation
import Observation

enum BackupError: LocalizedError {
    case noLibrary
    case unreadableLibrary
    case noDestination

    var errorDescription: String? {
        switch self {
        case .noLibrary: "バックアップする保存データがまだありません。"
        case .unreadableLibrary: "保存データを読めないため、バックアップしませんでした。"
        case .noDestination: "バックアップの保存先がありません。iCloud Drive を有効にするか、保存先を選んでください。"
        }
    }
}

/// ライブラリの控えを、iCloud Drive などのフォルダへ一方向にコピーする。
/// 元のライブラリは動かさない(同期されるフォルダに置くと、保存のたびに競合や退避が起きうるため)。
///
/// 控えの中身:
///   <保存先>/履歴/library-2026-12-19T16-40-05.json  … library.json の世代
///   <保存先>/Attachments/<セッション ID>/…           … 紐付けたスライド(世代を分けず 1 組)
/// 録音ファイルは含めない。
enum LibraryBackup {
    static let libraryFileName = "library.json"
    static let attachmentsDirectoryName = "Attachments"
    /// 新しい順にこの数までは、すべての世代を残す。
    static let recentGenerations = 10
    /// それより古いものは 1 日 1 世代にして、この日数ぶん残す。
    static let dailyGenerations = 30

    struct Generation: Identifiable, Hashable, Sendable {
        let url: URL
        let date: Date
        var id: URL { url }
    }

    enum Outcome: Equatable, Sendable {
        case written(URL)
        /// 最新の世代と中身が同じだったので、世代を増やさなかった。
        case unchanged
    }

    // MARK: - 保存先

    static var iCloudDriveURL: URL? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue ? url : nil
    }

    /// 既定の保存先: iCloud Drive の「ぎじろくん」フォルダ。iCloud Drive が無ければ nil。
    static var defaultFolder: URL? {
        iCloudDriveURL?.appendingPathComponent("ぎじろくん", isDirectory: true)
    }

    /// 設定画面に出す、読みやすい場所の表記。
    static func displayPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        if let cloud = iCloudDriveURL?.standardizedFileURL.path, path == cloud || path.hasPrefix(cloud + "/") {
            return "iCloud Drive" + path.dropFirst(cloud.count)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    static func historyURL(in destination: URL) -> URL {
        destination.appendingPathComponent("履歴", isDirectory: true)
    }

    static func attachmentsURL(in destination: URL) -> URL {
        destination.appendingPathComponent(attachmentsDirectoryName, isDirectory: true)
    }

    // MARK: - 控えを取る

    /// いまの library.json を新しい世代として書き、スライドのファイルを写す。
    @discardableResult
    static func snapshot(root: URL, to destination: URL, now: Date = Date()) throws -> Outcome {
        let fm = FileManager.default
        let source = root.appendingPathComponent(libraryFileName)
        guard fm.fileExists(atPath: source.path) else { throw BackupError.noLibrary }
        let data = try Data(contentsOf: source)
        // 壊れた内容を控えにしない。
        guard sessionCount(in: data) != nil else { throw BackupError.unreadableLibrary }

        let history = historyURL(in: destination)
        try fm.createDirectory(at: history, withIntermediateDirectories: true)
        try copyMissingFiles(
            from: root.appendingPathComponent(attachmentsDirectoryName, isDirectory: true),
            to: attachmentsURL(in: destination), replaceChanged: true)

        let existing = generations(in: destination)
        if let latest = existing.first, (try? Data(contentsOf: latest.url)) == data {
            return .unchanged
        }
        let url = history.appendingPathComponent("library-\(stampFormatter.string(from: now)).json")
        try data.write(to: url, options: .atomic)

        for old in generationsToDelete(generations(in: destination)) {
            try? fm.removeItem(at: old.url)
        }
        return .written(url)
    }

    /// 控えの世代(新しい順)。
    static func generations(in destination: URL) -> [Generation] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: historyURL(in: destination), includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url -> Generation? in
            let name = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "json", name.hasPrefix("library-"),
                let date = stampFormatter.date(from: String(name.dropFirst("library-".count)))
            else { return nil }
            return Generation(url: url, date: date)
        }
        .sorted { $0.date > $1.date }
    }

    /// 残す数を超えた世代。新しい `recentGenerations` 件はすべて残し、
    /// それより古いものは日ごとに最新の 1 件だけを `dailyGenerations` 日ぶん残す。
    static func generationsToDelete(_ all: [Generation], calendar: Calendar = .current) -> [Generation] {
        let sorted = all.sorted { $0.date > $1.date }
        var keptDays: Set<Date> = []
        var delete: [Generation] = []
        for generation in sorted.dropFirst(recentGenerations) {
            let day = calendar.startOfDay(for: generation.date)
            if keptDays.contains(day) || keptDays.count >= dailyGenerations {
                delete.append(generation)
            } else {
                keptDays.insert(day)
            }
        }
        return delete
    }

    /// 読める保存データならセッション数、読めなければ nil。
    static func sessionCount(in data: Data) -> Int? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(Library.self, from: data))?.sessions.count
    }

    static func sessionCount(of generation: Generation) -> Int? {
        (try? Data(contentsOf: generation.url)).flatMap(sessionCount(in:))
    }

    // MARK: - 復元

    /// 控えの世代でライブラリを置き換える。いまの library.json は消さずに別名で残し、その場所を返す。
    /// スライドのファイルは、ライブラリに無いものだけを控えから戻す。
    @discardableResult
    static func restore(_ generation: Generation, from destination: URL, to root: URL, now: Date = Date()) throws
        -> URL?
    {
        let fm = FileManager.default
        let data = try Data(contentsOf: generation.url)
        guard sessionCount(in: data) != nil else { throw BackupError.unreadableLibrary }

        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let current = root.appendingPathComponent(libraryFileName)
        var setAside: URL?
        if fm.fileExists(atPath: current.path) {
            let aside = root.appendingPathComponent("library.before-restore-\(stampFormatter.string(from: now)).json")
            try fm.moveItem(at: current, to: aside)
            setAside = aside
        }
        do {
            try data.write(to: current, options: .atomic)
        } catch {
            // 書けなかったら、よけておいたファイルを元に戻す。
            if let setAside { try? fm.moveItem(at: setAside, to: current) }
            throw error
        }
        try copyMissingFiles(
            from: attachmentsURL(in: destination),
            to: root.appendingPathComponent(attachmentsDirectoryName, isDirectory: true), replaceChanged: false)
        return setAside
    }

    // MARK: - 部品

    /// `source` 以下のファイルを、同じ相対パスで `target` へ写す。コピー先からは何も消さない。
    /// - Parameter replaceChanged: 大きさが違う同名のファイルを置き換えるか。false なら既にあるものには触れない。
    private static func copyMissingFiles(from source: URL, to target: URL, replaceChanged: Bool) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path) else { return }
        let base = source.standardizedFileURL.path
        guard let enumerator = fm.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])
        else { return }
        for case let file as URL in enumerator {
            let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true, file.lastPathComponent != ".DS_Store" else { continue }
            let path = file.standardizedFileURL.path
            guard path.hasPrefix(base + "/") else { continue }
            let copy = target.appendingPathComponent(String(path.dropFirst(base.count + 1)))

            if fm.fileExists(atPath: copy.path) {
                let copySize = (try? copy.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
                guard replaceChanged, copySize != values?.fileSize else { continue }
                try fm.removeItem(at: copy)
            }
            try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: file, to: copy)
        }
    }

    /// ファイル名に入れる日時。並べ替えと読み戻しができる形にする。
    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        return formatter
    }()
}

/// いつバックアップするかを決め、設定画面に出す状態を持つ。
@MainActor
@Observable
final class BackupController {
    private(set) var lastBackupAt: Date?
    private(set) var lastError: String?
    private(set) var isRunning = false

    /// 編集が続いている間の間隔。録音中は数秒ごとに保存されるので、そのたびには写さない。
    static let throttle: TimeInterval = 300
    /// 録音・補正・要約などの区切りで保存されたあと、写すまでの間。
    static let soon: TimeInterval = 5

    /// 自動のバックアップが失敗し始めたときに一度だけ呼ぶ(同じ理由で何度も知らせない)。
    @ObservationIgnored var onFailure: ((String) -> Void)?

    @ObservationIgnored private let store: LibraryStore
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var pendingDeadline: Date?
    /// 最後のバックアップより後に保存があったか。
    @ObservationIgnored private var dirty = false

    private var defaults: UserDefaults { .standard }
    private static let environment = ProcessInfo.processInfo.environment

    /// 開発用: 試験用の保存先(GIJIROKUN_DATA_DIR)で動いているときは、控えの場所も
    /// GIJIROKUN_BACKUP_DIR で指定しない限りバックアップしない。試験が本物の控えに触れないようにするため。
    private static var usesTestLibrary: Bool { environment["GIJIROKUN_DATA_DIR"]?.isEmpty == false }
    private static var testDestination: URL? {
        guard let path = environment["GIJIROKUN_BACKUP_DIR"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    init(store: LibraryStore) {
        self.store = store
        if !Self.usesTestLibrary {
            let stored = defaults.double(forKey: SettingsKey.backupLastAt)
            if stored > 0 { lastBackupAt = Date(timeIntervalSince1970: stored) }
        }
    }

    var isEnabled: Bool {
        if Self.usesTestLibrary { return Self.testDestination != nil }
        return defaults.bool(forKey: SettingsKey.backupEnabled)
    }

    var destination: URL? {
        if Self.usesTestLibrary { return Self.testDestination }
        if let path = defaults.string(forKey: SettingsKey.backupFolder), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return LibraryBackup.defaultFolder
    }

    /// ライブラリが保存されたら呼ぶ。区切りの保存なら数秒後、それ以外は間隔をあけて写す。
    func noteSaved(milestone: Bool) {
        guard isEnabled else { return }
        dirty = true
        let delay = milestone ? Self.soon : Self.throttle
        let deadline = Date().addingTimeInterval(delay)
        if let pendingDeadline, pendingDeadline <= deadline { return }
        pending?.cancel()
        pendingDeadline = deadline
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            self.pendingDeadline = nil
            await self.run()
        }
    }

    /// 設定画面の「今すぐバックアップ」。
    func backupNow() async {
        store.saveNow()
        pending?.cancel()
        pending = nil
        pendingDeadline = nil
        dirty = true
        await run()
    }

    /// 終了の直前に、まだ写していない変更があれば写す。
    func backupBeforeQuit() {
        pending?.cancel()
        guard isEnabled, dirty, !store.loadFailed, let destination else { return }
        if (try? LibraryBackup.snapshot(root: store.rootURL, to: destination)) != nil {
            dirty = false
            recordSuccess()
        }
    }

    func generations() async -> [(generation: LibraryBackup.Generation, sessions: Int?)] {
        guard let destination else { return [] }
        return await Task.detached {
            LibraryBackup.generations(in: destination).map { ($0, LibraryBackup.sessionCount(of: $0)) }
        }.value
    }

    /// 控えの世代でライブラリを置き換え、読み直す。よけた元ファイルの名前を返す。
    func restore(_ generation: LibraryBackup.Generation) throws -> String? {
        guard let destination else { throw BackupError.noDestination }
        store.saveNow()
        let setAside = try LibraryBackup.restore(generation, from: destination, to: store.rootURL)
        store.reload()
        noteSaved(milestone: true)
        return setAside?.lastPathComponent
    }

    private func run() async {
        guard isEnabled, dirty, !isRunning else { return }
        guard !store.loadFailed else {
            // 読み込みに失敗して空で始まったライブラリを、良い控えの上に重ねない。
            lastError = "保存データを読み込めなかったため、バックアップを止めています。"
            return
        }
        guard let destination else {
            lastError = BackupError.noDestination.localizedDescription
            return
        }
        isRunning = true
        dirty = false
        let root = store.rootURL
        let result = await Task.detached {
            Result { try LibraryBackup.snapshot(root: root, to: destination) }
        }.value
        isRunning = false
        switch result {
        case .success:
            recordSuccess()
        case .failure(let error):
            dirty = true
            let message = error.localizedDescription
            let isNew = lastError != message
            lastError = message
            if isNew { onFailure?(message) }
        }
    }

    private func recordSuccess() {
        lastBackupAt = Date()
        lastError = nil
        if !Self.usesTestLibrary {
            defaults.set(lastBackupAt?.timeIntervalSince1970, forKey: SettingsKey.backupLastAt)
        }
    }
}
