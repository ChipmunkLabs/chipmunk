import Foundation

enum CodingDraftIndentStyle: String, CaseIterable {
    case two = "2 spaces", four = "4 spaces", tab = "Tab"
    var text: String { self == .two ? "  " : self == .four ? "    " : "\t" }
    var unindentWidth: Int { self == .two ? 2 : 4 }
}

/// UTF-16 positions are used only for AppKit editing coordinates. Line
/// boundaries are retained exactly, including CRLF, CR and Unicode separators.
struct CodingDraftLineMap {
    let starts: [Int]
    let length: Int
    let newlineKind: CodingDraftTextOperations.Newline

    init(_ text: String) {
        let ns = text as NSString
        var result = [0], i = 0
        var lf = false, crlf = false, cr = false, other = false
        while i < ns.length {
            switch ns.character(at: i) {
            case 13:
                i += 1
                if i < ns.length, ns.character(at: i) == 10 { i += 1; crlf = true }
                else { cr = true }
                result.append(i)
            case 10:
                lf = true; i += 1; result.append(i)
            case 0x85, 0x2028, 0x2029, 0xB, 0xC:
                other = true; i += 1; result.append(i)
            default: i += 1
            }
        }
        starts = result; length = ns.length
        let count = [lf, crlf, cr, other].filter { $0 }.count
        newlineKind = count > 1 || other ? .mixed : crlf ? .crlf : cr ? .cr : .lf
    }

    var count: Int { starts.count }

    func index(at offset: Int) -> Int {
        let clamped = max(0, min(length, offset))
        var lo = 0, hi = starts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if starts[mid] <= clamped { lo = mid + 1 } else { hi = mid }
        }
        return max(0, lo - 1)
    }

    func range(of line: Int) -> NSRange? {
        guard starts.indices.contains(line) else { return nil }
        let end = line + 1 < starts.count ? starts[line + 1] : length
        return NSRange(location: starts[line], length: end - starts[line])
    }
}

struct CodingDraftCursor: Equatable {
    var line: Int = 1
    var column: Int = 1
    var lineCount: Int = 1
    var selectedCharacters: Int = 0
    var bytes: Int = 0

    static func position(text: String, selection: NSRange, map: CodingDraftLineMap? = nil, byteCount: Int? = nil) -> Self {
        let map = map ?? CodingDraftLineMap(text), ns = text as NSString
        let proposed = min(ns.length, selection.location == NSNotFound ? 0 : max(0, selection.location))
        let offset = CodingDraftTextOperations.editingBoundary(atOrBefore: proposed, in: ns)
        let line = map.index(at: offset), start = map.starts[line]
        let columnText = ns.substring(with: NSRange(location: start, length: offset - start))
        let proposedEnd = offset + max(0, min(selection.length, ns.length - offset))
        let end = CodingDraftTextOperations.editingBoundary(atOrBefore: proposedEnd, in: ns)
        let selected = ns.substring(with: NSRange(location: offset, length: max(0, end - offset))).count
        return Self(line: line + 1, column: columnText.count + 1, lineCount: map.count,
                    selectedCharacters: selected, bytes: byteCount ?? text.utf8.count)
    }
}

enum CodingDraftTextOperations {
    struct Mutation: Equatable {
        let range: NSRange
        let replacement: String
        let selection: NSRange

        func applying(to text: String) -> String? {
            let ns = text as NSString
            guard CodingDraftTextOperations.valid(range, length: ns.length),
                  CodingDraftTextOperations.editingBoundary(atOrBefore: range.location, in: ns) == range.location,
                  CodingDraftTextOperations.editingBoundary(atOrBefore: NSMaxRange(range), in: ns) == NSMaxRange(range),
                  let range = Range(range, in: text) else { return nil }
            var copy = text
            copy.replaceSubrange(range, with: replacement)
            return copy
        }
    }

    enum Newline: String, Equatable {
        case lf = "LF", crlf = "CRLF", cr = "CR", mixed = "Mixed"
        var text: String {
            switch self {
            case .lf, .mixed: "\n"
            case .crlf: "\r\n"
            case .cr: "\r"
            }
        }
    }

    static func newlineKind(_ text: String) -> Newline { CodingDraftLineMap(text).newlineKind }

    private struct Change {
        let location: Int
        let removed: Int
        let inserted: Int
    }

    /// A caret Tab inserts indentation, while a selected range indents the
    /// touched whole lines. Shift-Tab removes only leading indentation, never
    /// source characters. Line terminators are copied byte-for-byte.
    static func indent(text: String, selection: NSRange, style: CodingDraftIndentStyle, forward: Bool) -> Mutation? {
        let ns = text as NSString
        guard valid(selection, length: ns.length),
              editingBoundary(atOrBefore: selection.location, in: ns) == selection.location,
              editingBoundary(atOrBefore: NSMaxRange(selection), in: ns) == NSMaxRange(selection),
              Range(selection, in: text) != nil else { return nil }
        if forward && selection.length == 0 {
            return .init(range: selection, replacement: style.text,
                         selection: NSRange(location: selection.location + style.text.utf16.count, length: 0))
        }
        let map = CodingDraftLineMap(text), first = map.index(at: selection.location)
        let lastOffset = selection.length == 0 ? selection.location : NSMaxRange(selection) - 1
        let last = map.index(at: lastOffset)
        guard let firstRange = map.range(of: first), let lastRange = map.range(of: last) else { return nil }
        var replacement = "", changes: [Change] = []
        for line in first...last {
            guard let range = map.range(of: line), Range(range, in: text) != nil else { return nil }
            let row = ns.substring(with: range)
            let rowNS = row as NSString
            if forward {
                replacement += style.text + row
                changes.append(.init(location: range.location, removed: 0, inserted: style.text.utf16.count))
            } else {
                var remove = 0
                if rowNS.length > 0, rowNS.character(at: 0) == 9 { remove = 1 }
                else {
                    while remove < min(style.unindentWidth, rowNS.length), rowNS.character(at: remove) == 32 { remove += 1 }
                }
                replacement += rowNS.substring(from: remove)
                if remove > 0 { changes.append(.init(location: range.location, removed: remove, inserted: 0)) }
            }
        }
        guard !changes.isEmpty else { return nil }
        let range = NSRange(location: firstRange.location, length: NSMaxRange(lastRange) - firstRange.location)
        func transformed(_ offset: Int, afterInsertion: Bool) -> Int {
            var delta = 0
            for change in changes {
                if offset < change.location { break }
                if offset == change.location { return change.location + delta + (afterInsertion ? change.inserted : 0) }
                if offset < change.location + change.removed { return change.location + delta + change.inserted }
                delta += change.inserted - change.removed
            }
            return offset + delta
        }
        let start = transformed(selection.location, afterInsertion: selection.length == 0)
        let end = transformed(NSMaxRange(selection), afterInsertion: true)
        return Mutation(range: range, replacement: replacement,
                        selection: NSRange(location: start, length: max(0, end - start)))
    }

    /// Insert only the current line's leading whitespace and its exact
    /// newline style (or the original file's preferred style at EOF).
    /// This is an explicit Return key behavior, not code completion.
    static func newline(text: String, selection: NSRange, preferred: Newline) -> Mutation? {
        let ns = text as NSString
        guard valid(selection, length: ns.length),
              editingBoundary(atOrBefore: selection.location, in: ns) == selection.location,
              editingBoundary(atOrBefore: NSMaxRange(selection), in: ns) == NSMaxRange(selection),
              Range(selection, in: text) != nil else { return nil }
        let map = CodingDraftLineMap(text), line = map.index(at: selection.location)
        guard let range = map.range(of: line) else { return nil }
        var prefix = 0
        while prefix < range.length, prefix < selection.location - range.location {
            let c = ns.character(at: range.location + prefix)
            if c != 32 && c != 9 { break }
            prefix += 1
        }
        let ending: String
        let end = NSMaxRange(range)
        if range.length >= 2, ns.character(at: end-2) == 13, ns.character(at: end-1) == 10 { ending = "\r\n" }
        else if range.length > 0, [10,13,0x85,0x2028,0x2029,0xB,0xC].contains(ns.character(at: end-1)) {
            ending = ns.substring(with: NSRange(location: end-1, length: 1))
        } else { ending = preferred.text }
        let spaces = ns.substring(with: NSRange(location: range.location, length: prefix))
        let insertion = ending + spaces
        return Mutation(range: selection, replacement: insertion,
                        selection: NSRange(location: selection.location + insertion.utf16.count, length: 0))
    }

    /// NSTextView may briefly present a UTF-16 position between the two
    /// units of a scalar. Never split a surrogate pair during native edit
    /// validation or cursor reporting; combining marks remain editable.
    static func scalarBoundary(atOrBefore proposed: Int, in text: NSString) -> Int {
        let offset = max(0, min(text.length, proposed))
        guard offset > 0, offset < text.length,
              (0xD800...0xDBFF).contains(text.character(at: offset - 1)),
              (0xDC00...0xDFFF).contains(text.character(at: offset)) else { return offset }
        return offset - 1
    }

    static func editingBoundary(atOrBefore proposed: Int, in text: NSString) -> Int {
        let offset = scalarBoundary(atOrBefore: proposed, in: text)
        guard offset > 0, offset < text.length,
              text.character(at: offset - 1) == 13, text.character(at: offset) == 10 else { return offset }
        return offset - 1
    }

    static func valid(_ range: NSRange, length: Int) -> Bool {
        range.location != NSNotFound && range.location >= 0 && range.length >= 0 &&
            range.location <= length && range.length <= length - range.location
    }
}
