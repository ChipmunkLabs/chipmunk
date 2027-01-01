import Foundation

/// A line has a stable identity across split and unified layouts. Its left
/// and right numbers are source coordinates, independent of display order.
struct DiffLine: Identifiable, Equatable {
    struct ID: Hashable { let file: Int; let offset: Int }
    enum Kind { case file, hunk, information, context, deletion, insertion }
    let id: ID
    let kind: Kind
    let text: String
    var old: Int?
    var new: Int?
    var emphasis: [Range<Int>] = []
    var exactSource: ReviewPatch.ExactReviewLine?
    var byteDetail: String? { changed ? exactSource?.detail : nil }
    var changed: Bool { kind == .deletion || kind == .insertion }
    var location: String {
        if let new { return "new line \(new)" }
        if let old { return "old line \(old)" }
        return "metadata"
    }
}

struct DiffRow: Identifiable {
    let line: DiffLine
    var paired: DiffLine?
    var startsChange = false
    var folded = 0
    var id: DiffLine.ID { line.id }

    /// Keep three context lines beside each change. Source coordinates and
    /// note identities are unchanged when a group is expanded or searched.
    static func folding(_ rows: [Self], expanded: Set<DiffLine.ID>, notes: Set<DiffLine.ID>) -> [Self] {
        var result: [Self] = []
        var i = 0
        while i < rows.count {
            let start = i
            while i < rows.count && rows[i].line.kind == .context && !notes.contains(rows[i].id) { i += 1 }
            if i == start { result.append(rows[i]); i += 1; continue }
            if i - start <= 10 || expanded.contains(rows[start + 3].id) {
                result.append(contentsOf: rows[start..<i])
                continue
            }
            result.append(contentsOf: rows[start..<(start + 3)])
            var gap = rows[start + 3]
            gap.folded = i - start - 6
            result.append(gap)
            result.append(contentsOf: rows[(i - 3)..<i])
        }
        return result
    }
}

struct LineDiff {
    let unified: [DiffRow]
    let split: [DiffRow]

    init(file: ReviewPatch.File) {
        var rows = [DiffRow]()
        var pairs = [DiffRow]()
        var old: Int?, new: Int?
        var removals = [DiffLine](), additions = [DiffLine]()
        var budget = 1_000_000
        func flush() {
            let n = max(removals.count, additions.count)
            guard n > 0 else { return }
            // Align a replacement with the most similar line when the
            // author added a guard, comment or declaration next to it.
            let swapped = removals.count > additions.count
            let short = swapped ? additions : removals
            let long = swapped ? removals : additions
            let map = Self.align(short, against: long)
            for index in long.indices {
                guard let match = map[index] else {
                    pairs.append(DiffRow(line: long[index], startsChange: index == 0))
                    continue
                }
                let i = swapped ? index : match
                let j = swapped ? match : index
                let diff = Self.changedRanges(removals[i].text, additions[j].text, budget: &budget)
                removals[i].emphasis = diff.0
                additions[j].emphasis = diff.1
                pairs.append(DiffRow(line: removals[i], paired: additions[j], startsChange: index == 0))
            }
            for (i, line) in (removals + additions).enumerated() {
                rows.append(DiffRow(line: line, startsChange: i == 0))
            }
            removals.removeAll(keepingCapacity: true)
            additions.removeAll(keepingCapacity: true)
        }

        let header = DiffRow(line: DiffLine(id: .init(file: file.id, offset: -1), kind: .file, text: file.path))
        rows.append(header)
        pairs.append(header)
        for (offset, raw) in file.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let id = DiffLine.ID(file: file.id, offset: offset)
            let line: DiffLine
            if raw.hasPrefix("@@ ") {
                let fields = raw.split(separator: " ", maxSplits: 3)
                old = fields.count >= 3 ? Self.start(fields[1], prefix: "-") : nil
                new = fields.count >= 3 ? Self.start(fields[2], prefix: "+") : nil
                line = DiffLine(id: id, kind: .hunk, text: String(raw))
            } else if let left = old, let right = new {
                let text = String(raw.dropFirst())
                switch raw.first {
                case "-":
                    if !additions.isEmpty { flush() }
                    removals.append(DiffLine(id: id, kind: .deletion, text: text, old: left, exactSource: file.exactLines[offset]))
                    old = left + 1
                    continue
                case "+":
                    additions.append(DiffLine(id: id, kind: .insertion, text: text, new: right, exactSource: file.exactLines[offset]))
                    new = right + 1
                    continue
                case " ":
                    line = DiffLine(id: id, kind: .context, text: text, old: left, new: right, exactSource: file.exactLines[offset])
                    old = left + 1
                    new = right + 1
                default:
                    guard !raw.isEmpty else { continue }
                    line = DiffLine(id: id, kind: .information, text: String(raw))
                }
            } else {
                guard !raw.isEmpty, !raw.hasPrefix("diff --git "), !raw.hasPrefix("index "),
                      !raw.hasPrefix("--- "), !raw.hasPrefix("+++ ") else { continue }
                line = DiffLine(id: id, kind: .information, text: String(raw))
            }
            flush()
            let row = DiffRow(line: line)
            rows.append(row)
            pairs.append(row)
        }
        flush()
        unified = rows
        split = pairs
    }

    private static func align(_ short: [DiffLine], against long: [DiffLine]) -> [Int: Int] {
        guard !short.isEmpty else { return [:] }
        guard short.count < long.count, short.count * long.count < 4096 else {
            return Dictionary(uniqueKeysWithValues: short.indices.map { ($0, $0) })
        }
        func words(_ line: DiffLine) -> Set<Substring> {
            Set(line.text.prefix(240).split { !$0.isNumber && !$0.isLetter && $0 != "_" })
        }
        let tokens = long.map(words)
        var result: [Int: Int] = [:], next = 0
        for (i, line) in short.enumerated() {
            let source = words(line)
            var best = next, score = -1.0
            for j in next...(long.count - short.count + i) {
                let total = max(1, source.count + tokens[j].count)
                let similarity = Double(source.intersection(tokens[j]).count) / Double(total)
                if similarity > score { best = j; score = similarity }
            }
            result[best] = i
            next = best + 1
        }
        return result
    }

    private static func start(_ part: Substring, prefix: Character) -> Int? {
        guard part.first == prefix,
              let number = Int(part.dropFirst().prefix(while: { $0 != "," })),
              (0...Int.max - ReviewPatch.maxBytes).contains(number) else { return nil }
        return number
    }

    /// Bound work on large generated patches. Fall back to highlighting the
    /// changed middle when a full character diff would be too expensive.
    static func changedRanges(_ a: String, _ b: String, budget: inout Int) -> ([Range<Int>], [Range<Int>]) {
        guard a != b, a.utf8.count <= 8192, b.utf8.count <= 8192 else { return ([], []) }
        let lhs = Array(a), rhs = Array(b)
        let prefix = zip(lhs, rhs).prefix(while: ==).count
        let suffix = zip(lhs.dropFirst(prefix).reversed(), rhs.dropFirst(prefix).reversed()).prefix(while: ==).count
        let l = prefix..<(lhs.count - suffix), r = prefix..<(rhs.count - suffix)
        let work = (l.count + r.count) * (l.count + r.count)
        guard !l.isEmpty, !r.isEmpty, work <= min(budget, 65_536) else {
            return (l.isEmpty ? [] : [l], r.isEmpty ? [] : [r])
        }
        budget -= work
        let changes = rhs[r].difference(from: lhs[l])
        func grouped(_ offsets: [Int]) -> [Range<Int>] {
            var ranges: [Range<Int>] = []
            for offset in offsets.sorted() {
                let index = offset + prefix
                if let last = ranges.last, last.upperBound == index {
                    ranges[ranges.count - 1] = last.lowerBound..<(index + 1)
                } else { ranges.append(index..<(index + 1)) }
            }
            return ranges
        }
        return (grouped(changes.removals.compactMap { if case .remove(let i, _, _) = $0 { return i }; return nil }),
                grouped(changes.insertions.compactMap { if case .insert(let i, _, _) = $0 { return i }; return nil }))
    }
}

extension ReviewPatch {
    /// Compare two in-memory versions without invoking git, executing files or
    /// touching the working directory. Keep trailing-newline changes visible.
    static func compare(_ original: String, _ revised: String, name: String = "Document") throws -> ReviewPatch {
        guard original.utf8.count + revised.utf8.count <= maxBytes else { throw ReviewIssue.tooLarge }
        guard !original.utf8.elementsEqual(revised.utf8) else { throw ReviewIssue("Both versions have the same bytes.") }
        let a = ByteLine.lines(original), b = ByteLine.lines(revised)
        guard a.count + b.count < 60_000 else { throw ReviewIssue("Compare a smaller section of this file.") }
        let (removed, inserted) = edits(a, b)
        let safe = String(name.prefix(120)).components(separatedBy: .controlCharacters.union(.newlines)).joined()
        var output = ["diff --git a/\(safe) b/\(safe)", "--- a/\(safe)", "+++ b/\(safe)",
                      "@@ -\(a.isEmpty ? 0 : 1),\(a.count) +\(b.isEmpty ? 0 : 1),\(b.count) @@"]
        var exactLines: [Int: ExactReviewLine] = [:]
        var annotations: [String] = []
        func append(_ line: ByteLine, prefix: String, location: String) {
            // A separately rendered byte detail disambiguates escaped controls
            // and canonically equivalent Unicode. It is not part of the source.
            exactLines[output.count] = .init(bytes: line.bytes, detail: line.detail)
            output.append(prefix + line.display)
            if prefix != " " { annotations.append(location + ": " + line.detail) }
        }
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if removed.contains(i) || j == b.count {
                append(a[i], prefix: "-", location: "Old line \(i + 1)"); i += 1
            } else if inserted.contains(j) || i == a.count {
                append(b[j], prefix: "+", location: "New line \(j + 1)"); j += 1
            } else {
                append(a[i], prefix: " ", location: "Context"); i += 1; j += 1
            }
        }
        let readablePatch = output.joined(separator: "\n")
        let annotated = readablePatch + "\n\nExact source byte annotations (not source lines):\n" + annotations.joined(separator: "\n")
        let file = File(id: 0, path: safe, text: readablePatch,
                        additions: inserted.count, deletions: removed.count, exactLines: exactLines)
        return try ReviewPatch(generatedText: annotated, file: file)
    }

    private struct ByteLine: Hashable {
        let bytes: Data
        let ending: String
        let body: Data
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.bytes == rhs.bytes }
        func hash(into hasher: inout Hasher) { hasher.combine(bytes) }

        static func lines(_ value: String) -> [Self] {
            let data = Array(value.utf8)
            var result: [Self] = [], start = 0, index = 0
            while index < data.count {
                if data[index] == 10 || data[index] == 13 {
                    let crlf = data[index] == 13 && index + 1 < data.count && data[index + 1] == 10
                    let end = index + (crlf ? 2 : 1)
                    let kind = crlf ? "CRLF" : data[index] == 13 ? "CR" : "LF"
                    result.append(.init(bytes: Data(data[start..<end]), ending: kind, body: Data(data[start..<index])))
                    start = end; index = end
                } else { index += 1 }
            }
            if start < data.count {
                result.append(.init(bytes: Data(data[start...]), ending: "No final newline", body: Data(data[start...])))
            }
            return result
        }

        var display: String {
            let value = String(decoding: body, as: UTF8.self)
            var result = ""
            for scalar in value.unicodeScalars {
                if scalar.value != 9 && (CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar)) {
                    result += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
                } else { result.unicodeScalars.append(scalar) }
            }
            return result
        }

        var detail: String {
            // Explicit exact byte runs for Unicode/control/tab characters and
            // trailing spaces. No byte-detail truncation: the global patch
            // bound refuses a comparison too large to review safely.
            let values = Array(body)
            let trailing = values.reversed().prefix { $0 == 32 || $0 == 9 }.count
            func exceptional(_ index: Int) -> Bool {
                let byte = values[index]
                return byte >= 128 || byte < 32 || byte == 127 || index >= values.count - trailing
            }
            guard values.indices.contains(where: exceptional) else { return ending }
            func hex(_ data: ArraySlice<UInt8>) -> String {
                data.map { String(format: "%02X", $0) }.joined(separator: " ")
            }
            if values.count <= 48 { return ending + " · UTF-8 " + hex(values[...]) }
            var runs: [String] = [], index = 0
            while index < values.count {
                guard exceptional(index) else { index += 1; continue }
                let start = index
                repeat { index += 1 } while index < values.count && exceptional(index)
                runs.append("bytes \(start + 1)…\(index): " + hex(values[start..<index]))
            }
            return ending + " · UTF-8 (" + String(values.count) + " bytes) · " + runs.joined(separator: " · ")
        }

    }

    /// Patience anchors partition long files into small edits. This avoids
    /// treating an entire source file as rewritten when only its ends changed.
    private static func edits(_ a: [ByteLine], _ b: [ByteLine]) -> (Set<Int>, Set<Int>) {
        var removed = Set<Int>(), inserted = Set<Int>()
        var budget = 9_000_000

        func uniques(_ lines: [ByteLine], _ span: Range<Int>) -> [ByteLine: Int] {
            var index: [ByteLine: Int] = [:]
            for i in span { index[lines[i]] = index[lines[i]] == nil ? i : -1 }
            return index
        }

        func anchors(_ left: Range<Int>, _ right: Range<Int>) -> [(Int, Int)] {
            let lhs = uniques(a, left), rhs = uniques(b, right)
            // Longest increasing subsequence of lines unique on both sides.
            var matches: [(Int, Int)] = [], tails: [Int] = [], parent: [Int] = []
            for i in left where lhs[a[i]] == i {
                guard let j = rhs[a[i]], j >= 0 else { continue }
                var low = 0, high = tails.count
                while low < high {
                    let mid = (low + high) / 2
                    if matches[tails[mid]].1 < j { low = mid + 1 } else { high = mid }
                }
                parent.append(low == 0 ? -1 : tails[low - 1])
                if low == tails.count { tails.append(matches.count) } else { tails[low] = matches.count }
                matches.append((i, j))
            }
            var index = tails.last ?? -1, selected: [(Int, Int)] = []
            while index >= 0 {
                selected.append(matches[index])
                index = parent[index]
            }
            return selected.reversed()
        }

        func visit(_ old: Range<Int>, _ new: Range<Int>, depth: Int) {
            let prefix = zip(a[old], b[new]).prefix(while: ==).count
            let suffix = zip(a[old].dropFirst(prefix).reversed(), b[new].dropFirst(prefix).reversed())
                .prefix(while: ==).count
            let left = (old.lowerBound + prefix)..<(old.upperBound - suffix)
            let right = (new.lowerBound + prefix)..<(new.upperBound - suffix)
            if left.isEmpty || right.isEmpty {
                removed.formUnion(left)
                inserted.formUnion(right)
                return
            }
            let total = left.count + right.count
            if total * total <= min(budget, 2_250_000) {
                budget -= total * total
                for change in b[right].difference(from: a[left]) {
                    switch change {
                    case .remove(let offset, _, _): removed.insert(left.lowerBound + offset)
                    case .insert(let offset, _, _): inserted.insert(right.lowerBound + offset)
                    }
                }
                return
            }
            let pins = depth < 6 ? anchors(left, right) : []
            if !pins.isEmpty {
                var i = left.lowerBound, j = right.lowerBound
                for (x, y) in pins {
                    if i < x || j < y { visit(i..<x, j..<y, depth: depth + 1) }
                    i = x + 1
                    j = y + 1
                }
                visit(i..<left.upperBound, j..<right.upperBound, depth: depth + 1)
                return
            }
            // A highly repetitive or generated section has no unique anchors.
            // Bound the work and keep identical aligned lines visible.
            let shared = min(left.count, right.count)
            for offset in 0..<shared {
                let i = left.lowerBound + offset, j = right.lowerBound + offset
                if a[i] != b[j] { removed.insert(i); inserted.insert(j) }
            }
            removed.formUnion(left.dropFirst(shared))
            inserted.formUnion(right.dropFirst(shared))
        }
        visit(a.indices, b.indices, depth: 0)
        return (removed, inserted)
    }
}
