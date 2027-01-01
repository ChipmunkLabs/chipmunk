import Foundation

/// A per-request, owner-chosen set of exact source-line intervals. Each
/// segment retains the reviewed immutable file identity and byte range; no
/// content outside these intervals is disclosed or accepted as a model edit
/// anchor. This plan stays in memory and never restores a prior approval.
struct CodingFocusedSourceContext {
    static let maxBytes = 8 * 1024
    static let testOutputLimit = 3 * 1024

    struct Selection: Equatable {
        let number: Int
        let firstLine: Int
        let lastLine: Int
    }

    struct Setting: Identifiable, Equatable {
        let number: Int
        var included = true
        var first = "1"
        var last: String
        var id: Int { number }

        var selection: Selection? {
            guard included, Self.validNumber(first), Self.validNumber(last),
                  let first = Int(first), let last = Int(last) else { return nil }
            return Selection(number: number, firstLine: first, lastLine: last)
        }

        private static func validNumber(_ text: String) -> Bool {
            (1...7).contains(text.utf8.count) && text.utf8.allSatisfy { (48...57).contains($0) }
        }
    }

    struct Segment {
        let selection: Selection
        let file: ProjectFile
        let range: Range<Int>
        let text: String
        var heading: String { "File \(selection.number) · \(file.id) · original lines \(selection.firstLine)–\(selection.lastLine) (only this excerpt)" }
    }

    let segments: [Segment]
    let byteCount: Int
    var allowedRanges: [Int: Range<Int>] { Dictionary(uniqueKeysWithValues: segments.map { ($0.selection.number, $0.range) }) }
    var sourceText: String { segments.map { $0.heading + "\n" + $0.text }.joined(separator: "\n\n") }

    static func settings(for files: [ProjectFile]) -> [Setting] {
        files.enumerated().map { i, file in
            Setting(number: i + 1, included: !file.text.isEmpty, last: String(max(1, lineRanges(file.text).count)))
        }
    }

    init(files: [ProjectFile], settings: [Setting]) throws {
        guard (1...ProjectBatchSelection.maxFiles).contains(files.count),
              settings.map(\.number) == Array(1...files.count), settings.contains(where: \.included) else {
            throw ProjectProblem("Choose at least one reviewed source excerpt to send to the model.")
        }
        let selected = settings.filter(\.included)
        let ranges = selected.compactMap(\.selection)
        guard ranges.count == selected.count else {
            throw ProjectProblem("Enter valid positive start and end line numbers for every included file.")
        }
        try self.init(files: files, selections: ranges)
    }

    init(files: [ProjectFile], selections: [Selection]) throws {
        guard (1...ProjectBatchSelection.maxFiles).contains(files.count), !selections.isEmpty,
              selections.count <= files.count, Set(selections.map(\.number)).count == selections.count else {
            throw ProjectProblem("Choose distinct reviewed source excerpts.")
        }
        var segments: [Segment] = [], count = 0
        for selected in selections.sorted(by: { $0.number < $1.number }) {
            guard (1...files.count).contains(selected.number), selected.firstLine > 0, selected.lastLine >= selected.firstLine else {
                throw ProjectProblem("An excerpt refers to an invalid file or line range.")
            }
            let file = files[selected.number - 1]
            let ranges = Self.lineRanges(file.text)
            guard selected.lastLine <= ranges.count else { throw ProjectProblem("The selected lines exceed the reviewed source: \(file.id).") }
            let byteRange = ranges[selected.firstLine - 1].lowerBound..<ranges[selected.lastLine - 1].upperBound
            let exact = Data(file.text.utf8).subdata(in: byteRange)
            guard !byteRange.isEmpty, let text = ProjectFolderScope.text(exact), text.utf8.elementsEqual(exact) else {
                throw ProjectProblem("Choose a nonempty source excerpt with complete UTF-8 lines.")
            }
            count += byteRange.count + file.id.utf8.count
            guard count <= Self.maxBytes else { throw ProjectProblem("Focused source excerpts must fit in 8 KB total. Narrow the line ranges or exclude a file.") }
            segments.append(Segment(selection: selected, file: file, range: byteRange, text: text))
        }
        self.segments = segments; byteCount = count
    }

    func matches(files: [ProjectFile]) -> Bool {
        segments.allSatisfy { segment in
            let number = segment.selection.number
            guard (1...files.count).contains(number), files[number - 1].sameVersion(as: segment.file) else { return false }
            let bytes = Data(files[number - 1].text.utf8)
            return segment.range.lowerBound >= 0 && segment.range.upperBound <= bytes.count &&
                bytes.subdata(in: segment.range).elementsEqual(segment.text.utf8)
        }
    }

    /// Logical physical lines, retaining LF, CRLF and standalone CR exactly.
    /// A trailing terminator belongs to the preceding line; an empty file
    /// has no editable anchor (the complete-file proposal can still fill it).
    static func lineRanges(_ text: String) -> [Range<Int>] {
        let bytes = Array(text.utf8)
        var start = 0, cursor = 0, ranges: [Range<Int>] = []
        while cursor < bytes.count {
            if bytes[cursor] == 13 {
                cursor += 1
                if cursor < bytes.count && bytes[cursor] == 10 { cursor += 1 }
                ranges.append(start..<cursor); start = cursor
            } else if bytes[cursor] == 10 {
                cursor += 1
                ranges.append(start..<cursor); start = cursor
            } else { cursor += 1 }
        }
        if start < bytes.count { ranges.append(start..<bytes.count) }
        return ranges
    }
}
