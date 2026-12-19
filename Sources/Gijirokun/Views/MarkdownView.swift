import SwiftUI

/// 要約表示用の簡易 Markdown 表示。見出し・箇条書き・引用・コードに対応する。
struct MarkdownView: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(MarkdownBlock.parse(markdown).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func view(for block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(Self.inline(text))
                .font(level <= 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                .padding(.top, level <= 2 ? 18 : 12)
                .padding(.bottom, 6)
        case .paragraph(let text):
            Text(Self.inline(text))
                .lineSpacing(4)
                .padding(.bottom, 8)
        case .bullet(let indent, let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Text(Self.inline(text))
                    .lineSpacing(4)
            }
            .padding(.leading, CGFloat(indent) * 18 + 4)
            .padding(.bottom, 5)
        case .quote(let text):
            Text(Self.inline(text))
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Rectangle().fill(.quaternary).frame(width: 3)
                }
                .padding(.bottom, 8)
        case .code(let text):
            Text(text)
                .font(.callout.monospaced())
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                .padding(.bottom, 8)
        case .rule:
            Divider().padding(.vertical, 8)
        }
    }

    private static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

enum MarkdownBlock {
    case heading(level: Int, text: String)
    case paragraph(String)
    case bullet(indent: Int, marker: String, text: String)
    case quote(String)
    case code(String)
    case rule

    static func parse(_ markdown: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var code: [String]?

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph = []
        }

        for rawLine in markdown.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if let lines = code {
                    blocks.append(.code(lines.joined(separator: "\n")))
                    code = nil
                } else {
                    flushParagraph()
                    code = []
                }
                continue
            }
            if code != nil {
                code?.append(rawLine)
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
            } else if trimmed.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" }), trimmed.count >= 3 {
                flushParagraph()
                blocks.append(.rule)
            } else if let heading = heading(trimmed) {
                flushParagraph()
                blocks.append(heading)
            } else if let bullet = bullet(rawLine) {
                flushParagraph()
                blocks.append(bullet)
            } else if trimmed.hasPrefix(">") {
                flushParagraph()
                blocks.append(.quote(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)))
            } else if trimmed.hasPrefix("|") {
                // 表は等幅でそのまま見せる。
                flushParagraph()
                if case .code(let previous)? = blocks.last, previous.hasPrefix("|") {
                    blocks[blocks.count - 1] = .code(previous + "\n" + trimmed)
                } else {
                    blocks.append(.code(trimmed))
                }
            } else {
                paragraph.append(trimmed)
            }
        }
        if let lines = code { blocks.append(.code(lines.joined(separator: "\n"))) }
        flushParagraph()
        return blocks
    }

    private static func heading(_ line: String) -> MarkdownBlock? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return .heading(level: hashes, text: String(line.dropFirst(hashes)).trimmingCharacters(in: .whitespaces))
    }

    private static func bullet(_ rawLine: String) -> MarkdownBlock? {
        let leading = rawLine.prefix { $0 == " " || $0 == "\t" }
        let indent = leading.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2
        let body = rawLine.dropFirst(leading.count)

        for marker in ["- ", "* ", "+ "] where body.hasPrefix(marker) {
            var text = String(body.dropFirst(2))
            var symbol = "•"
            if text.hasPrefix("[ ] ") {
                symbol = "☐"
                text = String(text.dropFirst(4))
            } else if text.lowercased().hasPrefix("[x] ") {
                symbol = "☑"
                text = String(text.dropFirst(4))
            }
            return .bullet(indent: indent, marker: symbol, text: text)
        }

        let digits = body.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 3 {
            let rest = body.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") {
                return .bullet(indent: indent, marker: "\(digits).", text: String(rest.dropFirst(2)))
            }
        }
        return nil
    }
}
