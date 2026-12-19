import Foundation

/// 翻訳の単位。音声認識の区切りは文の途中で切れることがあるので、
/// 文末までをひとまとめにしてから訳す。
struct SentenceGroup {
    /// このまとまりに含まれる区切りの ID(先頭の区切りに訳文を持たせる)。
    var segmentIDs: [UUID]
    var text: String
}

enum SentenceGrouper {
    private static let terminators: Set<Character> = [".", "!", "?", "。", "！", "？"]
    /// 文末が来なくても、これ以上は溜めない。
    private static let maxCharacters = 400

    /// 連続する区切りを文単位にまとめる。
    /// `includeIncomplete` が false のとき、文末に達していない末尾は含めない(録音中の逐次翻訳用)。
    static func groups(for segments: [TranscriptSegment], includeIncomplete: Bool = true) -> [SentenceGroup] {
        var result: [SentenceGroup] = []
        var ids: [UUID] = []
        var parts: [String] = []
        var length = 0

        func flush() {
            guard !ids.isEmpty else { return }
            result.append(SentenceGroup(segmentIDs: ids, text: parts.joined(separator: " ")))
            ids = []
            parts = []
            length = 0
        }

        for segment in segments {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            ids.append(segment.id)
            parts.append(text)
            length += text.count
            if let last = text.last, terminators.contains(last) || length >= maxCharacters {
                flush()
            }
        }
        if includeIncomplete { flush() }
        return result
    }
}
