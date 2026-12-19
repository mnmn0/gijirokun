import SwiftUI

/// 要約表示用の簡易 Markdown 表示。見出し・箇条書き・引用・コード・表に対応する。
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
        case .table(let header, let rows):
            table(header: header, rows: rows)
                .padding(.top, 2)
                .padding(.bottom, 10)
        }
    }

    private func table(header: [String], rows: [[String]]) -> some View {
        let columns = max(header.count, rows.map(\.count).max() ?? 0)
        return Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(0..<columns, id: \.self) { column in
                    cell(column < header.count ? header[column] : "")
                        .fontWeight(.semibold)
                }
            }
            .background(.quaternary.opacity(0.6))

            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                Divider()
                    .gridCellUnsizedAxes(.horizontal)
                GridRow {
                    ForEach(0..<columns, id: \.self) { column in
                        cell(column < row.count ? row[column] : "")
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
        .fixedSize(horizontal: false, vertical: true)
    }

    private func cell(_ text: String) -> some View {
        Text(Self.inline(text))
            .lineSpacing(3)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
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
    case table(header: [String], rows: [[String]])

    static func parse(_ markdown: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var code: [String]?
        var tableLines: [String] = []

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph = []
        }

        func flushTable() {
            guard !tableLines.isEmpty else { return }
            blocks.append(table(from: tableLines))
            tableLines = []
        }

        for rawLine in markdown.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if code == nil, trimmed.hasPrefix("|") {
                flushParagraph()
                tableLines.append(trimmed)
                continue
            }
            flushTable()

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
            } else {
                paragraph.append(trimmed)
            }
        }
        if let lines = code { blocks.append(.code(lines.joined(separator: "\n"))) }
        flushTable()
        flushParagraph()
        return blocks
    }

    /// `| a | b |` 形式の行の並びを表にする。2 行目の `|---|---|` は区切りなので捨てる。
    private static func table(from lines: [String]) -> MarkdownBlock {
        var rows = lines.map(cells)
        let header = rows.removeFirst()
        if let first = rows.first, !first.isEmpty, first.allSatisfy(isSeparator) {
            rows.removeFirst()
        }
        return .table(header: header, rows: rows)
    }

    private static func cells(_ line: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var escaped = false
        for character in line {
            if escaped {
                current.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|" {
                cells.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        cells.append(current)
        // 行頭と行末の `|` の外側は空なので落とす。
        if cells.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { cells.removeFirst() }
        if cells.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { cells.removeLast() }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func isSeparator(_ cell: String) -> Bool {
        let core = cell.trimmingCharacters(in: CharacterSet(charactersIn: ": "))
        return !core.isEmpty && core.allSatisfy { $0 == "-" }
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
