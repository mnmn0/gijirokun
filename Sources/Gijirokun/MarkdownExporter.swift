import Foundation

enum MarkdownExporter {
    /// 1 セッションを Markdown にする。`slideLink` はスライドのリンク先(なければ題名だけ載せる)。
    static func markdown(
        for session: Session, folderName: String?, slideLink: (SlideAttachment) -> String? = { _ in nil }
    ) -> String {
        var lines: [String] = ["# \(session.title)", ""]

        lines.append("- 日時: \(Format.dateTime(session.createdAt))")
        if !session.speaker.isEmpty { lines.append("- 登壇者: \(session.speaker)") }
        if let folderName { lines.append("- イベント: \(folderName)") }
        lines.append("- 録音時間: \(Format.duration(session.duration))")
        lines.append("- 言語: \(session.language.displayName)")
        if !session.slides.isEmpty {
            lines.append("- スライド:")
            for slide in session.slides {
                let title = slide.title.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
                if let link = slideLink(slide) {
                    lines.append("  - [\(title)](\(link))")
                } else {
                    lines.append("  - \(title)")
                }
            }
        }
        lines.append("")

        let summary = session.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty {
            lines.append(summary)
            lines.append("")
        }

        if session.hasTranscript {
            lines.append("## 文字起こし")
            lines.append("")
            for segment in session.segments {
                lines.append("**[\(Format.timestamp(segment.start))]** \(segment.text)")
                if let translation = segment.translation, !translation.isEmpty {
                    lines.append("")
                    lines.append("> \(translation)")
                }
                lines.append("")
            }
        }

        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
    }

    /// 「2026-12-19 題名.md」のようなファイル名。
    static func fileName(for session: Session) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "\(formatter.string(from: session.createdAt)) \(sanitize(session.title)).md"
    }

    static func sanitize(_ name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\?%*|\"<>\n\r\t")
        let cleaned = name.components(separatedBy: forbidden).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        let trimmed = String(cleaned.prefix(80))
        return trimmed.isEmpty || trimmed.hasPrefix(".") ? "無題" : trimmed
    }

    /// 複数のセッションを 1 つのフォルダへ書き出す。同名は連番で避ける。作ったフォルダを返す。
    /// 取り込んだスライドのファイルは `slides/` へコピーして相対リンクにする。
    @discardableResult
    static func export(
        _ sessions: [Session],
        folderNameFor: (Session) -> String?,
        slideURL: (Session, SlideAttachment) -> URL?,
        named name: String,
        into parent: URL
    ) throws -> URL {
        let fm = FileManager.default
        let directory = uniqueURL(parent.appendingPathComponent(sanitize(name), isDirectory: true))
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let slidesDirectory = directory.appendingPathComponent("slides", isDirectory: true)

        for session in sessions {
            var links: [UUID: String] = [:]
            for slide in session.slides {
                guard let source = slideURL(session, slide) else { continue }
                if source.isFileURL {
                    try fm.createDirectory(at: slidesDirectory, withIntermediateDirectories: true)
                    let copy = uniqueURL(slidesDirectory.appendingPathComponent(source.lastPathComponent))
                    try fm.copyItem(at: source, to: copy)
                    links[slide.id] = "slides/" + encodedPathComponent(copy.lastPathComponent)
                } else {
                    links[slide.id] = source.absoluteString
                }
            }
            let url = uniqueURL(directory.appendingPathComponent(fileName(for: session)))
            try markdown(for: session, folderName: folderNameFor(session), slideLink: { links[$0.id] })
                .write(to: url, atomically: true, encoding: .utf8)
        }
        return directory
    }

    static func encodedPathComponent(_ name: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "()/")
        return name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name
    }

    private static func uniqueURL(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        let parent = url.deletingLastPathComponent()
        for number in 2...999 {
            let name = ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
            let candidate = parent.appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return parent.appendingPathComponent("\(base) \(UUID().uuidString)").appendingPathExtension(ext)
    }
}
