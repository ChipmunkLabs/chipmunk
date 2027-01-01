import Foundation

private struct ArtifactDataLine {
    let number: Int
    let text: String
    let content: NSRange
    let ending: String
    let fenced: Bool

    static func read(_ body: String) -> [Self] {
        let source = body as NSString
        var offset = 0
        var result: [Self] = []
        var fence: (Character, Int)?
        while offset < source.length {
            let full = source.lineRange(for: NSRange(location: offset, length: 0))
            guard full.length > 0 else { break }
            let raw = source.substring(with: full)
            let ending = raw.hasSuffix("\r\n") ? "\r\n" : raw.hasSuffix("\n") ? "\n" : raw.hasSuffix("\r") ? "\r" : ""
            let content = NSRange(location: full.location, length: full.length - ending.utf16.count)
            let line = source.substring(with: content)
            let trimmed = line.drop(while: { $0 == " " })
            let indent = line.count - trimmed.count
            var inFence = fence != nil
            if indent <= 3, let marker = trimmed.first, marker == "`" || marker == "~" {
                let count = trimmed.prefix(while: { $0 == marker }).count
                if let open = fence {
                    if marker == open.0, count >= open.1, trimmed.dropFirst(count).allSatisfy(\.isWhitespace) { fence = nil }
                } else if count >= 3 { fence = (marker, count); inFence = true }
            }
            result.append(Self(number: result.count, text: line, content: content, ending: ending, fenced: inFence))
            offset = NSMaxRange(full)
        }
        return result
    }
}

/// Checklist operations affect one exact checkbox marker, not a fuzzy title.
struct ArtifactChecklist {
    struct TaskItem: Identifiable, Equatable {
        var id: Int { marker.location }
        let line: Int
        let title: String
        let checked: Bool
        let marker: NSRange
    }

    struct Row: Identifiable {
        var id: Int { line }
        let line: Int
        let text: String
        let task: TaskItem?
    }

    static func rows(in body: String) -> [Row] {
        let pattern = try! NSRegularExpression(pattern: #"^[ \t]*[-*+] \[([ xX])\](?:[ \t]+(.*))?$"#)
        return ArtifactDataLine.read(body).map { line in
            var task: TaskItem?
            if !line.fenced, let match = pattern.firstMatch(in: line.text, range: NSRange(location: 0, length: line.text.utf16.count)) {
                let marker = match.range(at: 1)
                let status = (line.text as NSString).substring(with: marker)
                let titleRange = match.range(at: 2)
                let title = titleRange.location == NSNotFound ? "" : (line.text as NSString).substring(with: titleRange)
                task = TaskItem(line: line.number, title: title, checked: status != " ",
                                marker: NSRange(location: line.content.location + marker.location, length: marker.length))
            }
            return Row(line: line.number, text: line.text, task: task)
        }
    }

    static func setting(_ task: TaskItem, checked: Bool, in body: String) throws -> String {
        guard rows(in: body).contains(where: { $0.task == task }) else { throw ArtifactSelection.Issue.stale }
        guard task.checked != checked else { return body }
        return (body as NSString).replacingCharacters(in: task.marker, with: checked ? "x" : " ")
    }
}

struct ArtifactTableGrid: Equatable {
    enum Alignment: String, CaseIterable {
        case plain, left, center, right
        var marker: String {
            switch self {
            case .plain: return "---"
            case .left: return ":---"
            case .center: return ":---:"
            case .right: return "---:"
            }
        }
        init?(marker: String) {
            var body = marker
            let left = body.hasPrefix(":"), right = body.hasSuffix(":")
            if left { body.removeFirst() }
            if right, !body.isEmpty { body.removeLast() }
            guard body.count >= 3, body.allSatisfy({ $0 == "-" }) else { return nil }
            self = left && right ? .center : left ? .left : right ? .right : .plain
        }
    }

    enum Issue: String, LocalizedError {
        case format = "Use a rectangular table with 1–12 named columns, up to 200 rows, and single-line cells of at most 4 KB."
        case size = "This table exceeds 80 KB. Choose a smaller portion."
        case csv = "Choose comma-separated UTF-8 text with a header row. Quoted commas and doubled quotes are supported; multiline or malformed cells are not."
        case stale = "This table or artifact changed. Reopen it before applying edits."
        case insertion = "The table would not be discoverable here. Close any open Markdown code fence or keep fewer than 24 editable tables in the artifact."
        var errorDescription: String? { rawValue }
    }

    static let maxRows = 200
    static let maxColumns = 12
    static let maxCellBytes = 4096
    static let maxBytes = 80_000
    var header: [String]
    var rows: [[String]]
    var alignments: [Alignment]

    static var blank: Self { Self(header: ["Column 1", "Column 2"], rows: [["", ""]], alignments: [.plain, .plain]) }

    private static func validCell(_ text: String) -> Bool {
        text.utf8.count <= maxCellBytes && text == text.trimmingCharacters(in: .whitespacesAndNewlines)
            && text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }

    var valid: Bool {
        (1...Self.maxColumns).contains(header.count) && alignments.count == header.count &&
        rows.count <= Self.maxRows && header.allSatisfy({ !$0.isEmpty && Self.validCell($0) }) &&
        rows.allSatisfy { $0.count == header.count && $0.allSatisfy(Self.validCell) } &&
        ([header] + rows).reduce(0) { $0 + $1.reduce(0) { $0 + $1.utf8.count } } <= Self.maxBytes
    }

    private static func escapedPipes(_ value: String) -> String {
        var result = "", slash = false
        for char in value {
            if char == "|", !slash { result.append("\\") }
            result.append(char)
            if char == "\\" { slash.toggle() } else { slash = false }
        }
        return result
    }

    func markdown(lineEnding: String = "\n") throws -> String {
        guard valid else { throw Issue.format }
        func row(_ cells: [String]) -> String { "| " + cells.map(Self.escapedPipes).joined(separator: " | ") + " |" }
        let result = ([row(header), row(alignments.map(\.marker))] + rows.map(row)).joined(separator: lineEnding)
        guard result.utf8.count <= Self.maxBytes else { throw Issue.size }
        return result
    }

    /// Quote every field and neutralize common formula prefixes. No formulas
    /// are evaluated, and only the exported CSV text is adjusted.
    func spreadsheetCSV() throws -> String {
        guard valid else { throw Issue.format }
        func safe(_ value: String) -> String {
            let normalized = value.precomposedStringWithCompatibilityMapping
                .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            let neutral = normalized.first.map { "=-+@".contains($0) } == true ? "'" + value : value
            return "\"" + neutral.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let text = ([header] + rows).map { $0.map(safe).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
        guard text.utf8.count <= Self.maxBytes * 3 else { throw Issue.size }
        return text
    }

    static func csv(_ text: String) throws -> Self {
        guard text.utf8.count <= maxBytes else { throw Issue.size }
        var bytes = Array(text.utf8)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        enum State: Equatable { case start, plain, quoted, afterQuote }
        var state = State.start
        var field: [UInt8] = [], row: [String] = [], all: [[String]] = []
        var index = 0, endedRow = false
        func finishField() throws {
            guard field.count <= maxCellBytes, row.count < maxColumns,
                  let value = String(bytes: field, encoding: .utf8) else { throw Issue.format }
            row.append(value)
            field.removeAll(keepingCapacity: true)
            state = .start
        }
        func finishRow() throws {
            try finishField()
            guard all.count <= maxRows else { throw Issue.format }
            all.append(row)
            row.removeAll(keepingCapacity: true)
            endedRow = true
        }
        while index < bytes.count {
            let byte = bytes[index], newline = byte == 10 || byte == 13
            endedRow = false
            switch state {
            case .quoted:
                if byte == 34 {
                    if index + 1 < bytes.count, bytes[index + 1] == 34 { field.append(34); index += 1 }
                    else { state = .afterQuote }
                } else if newline { throw Issue.csv }
                else { field.append(byte) }
            case .start, .plain, .afterQuote:
                if byte == 44 { try finishField() }
                else if newline {
                    try finishRow()
                    if byte == 13, index + 1 < bytes.count, bytes[index + 1] == 10 { index += 1 }
                } else if byte == 34, state == .start { state = .quoted }
                else if byte == 34 || state == .afterQuote { throw Issue.csv }
                else { field.append(byte); state = .plain }
            }
            guard field.count <= maxCellBytes else { throw Issue.format }
            index += 1
        }
        guard state != .quoted else { throw Issue.csv }
        if !endedRow, !bytes.isEmpty { try finishRow() }
        guard let header = all.first else { throw Issue.csv }
        let grid = Self(header: header, rows: Array(all.dropFirst()), alignments: Array(repeating: .plain, count: header.count))
        guard grid.valid else { throw Issue.format }
        _ = try grid.markdown()
        return grid
    }
}

struct ArtifactTableSnapshot: Identifiable, Equatable {
    var id: Int { range.location }
    let artifactID: UUID
    let revision: Int
    let original: String
    let range: NSRange
    let line: Int
    let newline: String
    let grid: ArtifactTableGrid

    var label: String { "Table at line \(line + 1) · \(grid.header.count) columns × \(grid.rows.count) rows" }

    private static func row(_ text: String) -> [String]? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.first == "|", trimmed.last == "|", trimmed.count >= 2,
              text.prefix(while: { $0 == " " }).count <= 3, !text.hasPrefix("\t") else { return nil }
        var cells: [String] = [], cell = "", slash = false
        for char in trimmed.dropFirst().dropLast() {
            if char == "|", !slash {
                guard cells.count + 1 < ArtifactTableGrid.maxColumns else { return nil }
                cells.append(cell.trimmingCharacters(in: .whitespaces)); cell = ""
            }
            else { cell.append(char) }
            if char == "\\" { slash.toggle() } else { slash = false }
        }
        guard !slash else { return nil }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        return cells
    }

    static func tables(in item: Artifact) -> [Self] {
        guard item.kind != .code else { return [] }
        let lines = ArtifactDataLine.read(item.body)
        var index = 0
        var result: [Self] = []
        while index + 1 < lines.count, result.count < 24 {
            let first = lines[index], second = lines[index + 1]
            guard !first.fenced, !second.fenced, let header = row(first.text), let separators = row(second.text),
                  header.count == separators.count else { index += 1; continue }
            let alignment = separators.compactMap(ArtifactTableGrid.Alignment.init(marker:))
            guard alignment.count == header.count else { index += 1; continue }
            var rows: [[String]] = []
            var validRows = true
            var next = index + 2
            let newline = first.ending
            while next < lines.count, !lines[next].fenced,
                  lines[next].text.trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                if let cells = row(lines[next].text), cells.count == header.count, rows.count < ArtifactTableGrid.maxRows,
                   lines[next - 1].ending == newline { rows.append(cells) }
                else { validRows = false }
                next += 1
            }
            let grid = ArtifactTableGrid(header: header, rows: rows, alignments: alignment)
            let end = NSMaxRange(lines[next - 1].content)
            if validRows, grid.valid, !newline.isEmpty {
                result.append(Self(artifactID: item.id, revision: item.revisionNumber, original: item.body,
                                   range: NSRange(location: first.content.location, length: end - first.content.location),
                                   line: index, newline: newline, grid: grid))
            }
            index = next
        }
        return result
    }

    func replacing(in item: Artifact, edited: ArtifactTableGrid) throws -> String {
        guard item.id == artifactID, item.revisionNumber == revision, item.body.utf8.elementsEqual(original.utf8),
              Self.tables(in: item).contains(self) else { throw ArtifactTableGrid.Issue.stale }
        if grid == edited { return item.body }
        let markdown = try edited.markdown(lineEnding: newline)
        let next = (original as NSString).replacingCharacters(in: range, with: markdown)
        guard next.utf8.count <= Artifact.textLimit else { throw ArtifactSelection.Issue.tooLarge }
        var candidate = item
        candidate.body = next
        let expected = NSRange(location: range.location, length: markdown.utf16.count)
        guard Self.tables(in: candidate).contains(where: { $0.range == expected }) else { throw ArtifactTableGrid.Issue.insertion }
        return next
    }
}
