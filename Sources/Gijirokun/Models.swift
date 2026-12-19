import Foundation

/// 文字起こしできる言語。
enum SpokenLanguage: String, Codable, CaseIterable, Identifiable {
    case japanese = "ja-JP"
    case english = "en-US"

    var id: String { rawValue }
    var locale: Locale { Locale(identifier: rawValue) }

    var displayName: String {
        switch self {
        case .japanese: "日本語"
        case .english: "英語"
        }
    }

    /// 日本語以外は日本語訳を付ける。
    var needsTranslation: Bool { self != .japanese }
}

/// 文字起こしの一区切り。
struct TranscriptSegment: Codable, Identifiable, Hashable {
    var id = UUID()
    /// 録音開始からの秒数。
    var start: TimeInterval
    var text: String
    /// 日本語訳(英語セッションのみ)。
    var translation: String?
    /// Codex で補正した場合の、補正前の認識結果。未補正なら nil。
    var originalText: String?
}

/// セッションに紐付けたスライド。取り込んだファイルか、Web 上の URL。
struct SlideAttachment: Codable, Identifiable, Hashable {
    enum Kind: String, Codable {
        case file
        case url
    }

    var id = UUID()
    var kind: Kind
    /// 表示名。
    var title: String
    /// `.file` なら保存先でのファイル名、`.url` なら URL 文字列。
    var location: String
}

/// 録音した 1 セッション。
struct Session: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    /// 自動で付けた題名のままなら true。要約時に Codex の題名で置き換えてよい。
    var titleIsAuto = true
    var speaker = ""
    var folderID: UUID?
    var createdAt = Date()
    var duration: TimeInterval = 0
    var language: SpokenLanguage = .japanese
    var segments: [TranscriptSegment] = []
    /// Codex が書いた要約(Markdown)。
    var summary = ""
    var summarizedAt: Date?
    var audioFileName: String?
    var slides: [SlideAttachment] = []

    var transcriptText: String {
        segments.map(\.text).joined(separator: "\n")
    }

    var hasTranscript: Bool { !segments.isEmpty }

    /// Codex による補正が入っているか。
    var hasCorrections: Bool { segments.contains { $0.originalText != nil } }
}

extension Session {
    init(title: String) {
        self.title = title
    }

    /// 古い library.json に無い項目は既定値で補う。項目を足しても既存のデータを読めるようにするため。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(title: try c.decodeIfPresent(String.self, forKey: .title) ?? "無題")
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? id
        titleIsAuto = try c.decodeIfPresent(Bool.self, forKey: .titleIsAuto) ?? false
        speaker = try c.decodeIfPresent(String.self, forKey: .speaker) ?? ""
        folderID = try c.decodeIfPresent(UUID.self, forKey: .folderID)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? createdAt
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 0
        language = try c.decodeIfPresent(SpokenLanguage.self, forKey: .language) ?? .japanese
        segments = try c.decodeIfPresent([TranscriptSegment].self, forKey: .segments) ?? []
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        summarizedAt = try c.decodeIfPresent(Date.self, forKey: .summarizedAt)
        audioFileName = try c.decodeIfPresent(String.self, forKey: .audioFileName)
        slides = try c.decodeIfPresent([SlideAttachment].self, forKey: .slides) ?? []
    }
}

/// カンファレンスやイベント単位のまとまり。
struct SessionFolder: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var createdAt = Date()
}

struct Library: Codable {
    var folders: [SessionFolder] = []
    var sessions: [Session] = []
}

extension Library {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        folders = try c.decodeIfPresent([SessionFolder].self, forKey: .folders) ?? []
        sessions = try c.decodeIfPresent([Session].self, forKey: .sessions) ?? []
    }
}

enum Format {
    /// 83 → "01:23"、3723 → "1:02:03"
    static func timestamp(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    /// 754 → "12分34秒"
    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h > 0 { return "\(h)時間\(m)分" }
        if m > 0 { return "\(m)分\(s)秒" }
        return "\(s)秒"
    }

    static func dateTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "yyyy年M月d日 H:mm"
        return f.string(from: date)
    }

    static func shortDateTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "M/d H:mm"
        return f.string(from: date)
    }
}
