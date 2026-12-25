import Foundation

/// One run of inline text: a stretch of characters sharing the same
/// emphasis styling. `code` runs are literal — no further inline
/// parsing happens inside them. A run with `math` set is a `$...$`
/// span: `text` and `math` both hold the inner TeX source, and the
/// renderer typesets it (falling back to the `$...$` source text when
/// the TeX is malformed or unsupported).
public struct MarkdownRun: Equatable, Sendable {
    public var text: String
    public var bold: Bool
    public var italic: Bool
    public var code: Bool
    public var math: String?

    public init(text: String, bold: Bool = false, italic: Bool = false, code: Bool = false, math: String? = nil) {
        self.text = text
        self.bold = bold
        self.italic = italic
        self.code = code
        self.math = math
    }
}

/// Horizontal alignment of one pipe-delimited table column, derived from
/// the optional colons in the separator row.
public enum MarkdownColumnAlignment: Equatable, Sendable {
    case none
    case left
    case center
    case right
}

/// A block-level Markdown element. All blocks except `codeBlock`,
/// `displayMath`, `horizontalRule`, and `table` carry inline-parsed
/// runs (table cells also carry inline-parsed runs); code blocks keep
/// their content verbatim, and display math keeps its TeX source for
/// the TeX renderer.
public enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, runs: [MarkdownRun])
    case paragraph(runs: [MarkdownRun])
    case quote(runs: [MarkdownRun])
    /// `start` is the number of the first ordered item (1 for unordered
    /// lists and lists that begin at 1); later items number sequentially
    /// from it, regardless of the numbers written in the source.
    case list(ordered: Bool, start: Int, items: [[MarkdownRun]])
    case codeBlock(language: String?, code: String)
    /// A `$$...$$` display-math block, holding the inner TeX source.
    case displayMath(source: String)
    /// A standalone rule line (`---`), rendered as a horizontal rule.
    case horizontalRule
    /// A pipe-delimited table with a parsed header row and body rows.
    /// Cell runs preserve inline Markdown and `$...$` math.
    case table(
        header: [[MarkdownRun]],
        rows: [[[MarkdownRun]]],
        alignments: [MarkdownColumnAlignment]
    )
}

/// Block-level Markdown parser for assistant replies.
///
/// Supports headings (`#`–`######`), fenced code blocks, block quotes,
/// unordered and ordered lists, pipe-delimited tables, standalone
/// `---` horizontal rules, paragraphs, inline `**bold**`, `*italic*`,
/// and `` `inline code` ``, plus inline `$...$` math and `$$...$$`
/// display-math blocks. Inline math becomes a math run and display math
/// a `displayMath` block; both are typeset by the TeX renderer, which
/// falls back to the source text when the TeX is malformed or
/// unsupported. Code spans and fenced code stay literal.
///
/// The parser is total: it never throws. Unbalanced markers stay
/// literal, an unclosed fence becomes a code block with the content
/// accumulated so far, an unclosed `$$` stays literal text so in-flight
/// or interrupted math remains readable, incomplete table headers or
/// separators stay readable paragraph text until a separator validates,
/// and empty input yields no blocks. Rendering is separate from storage
/// — the original message text is never modified.
public enum MarkdownParser {
    public static func parse(_ markdown: String) -> [MarkdownBlock] {
        var lines = markdown.components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var index = 0

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                index += 1
                continue
            }

            // Fenced code block.
            if trimmed.hasPrefix("```") {
                let language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                index += 1
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix("```") {
                        index += 1
                        break
                    }
                    codeLines.append(lines[index])
                    index += 1
                }
                blocks.append(.codeBlock(language: language.isEmpty ? nil : language,
                                         code: codeLines.joined(separator: "\n")))
                continue
            }

            // Display math: a line starting with `$$`, closed by the
            // next `$$` (possibly on a later line, e.g. an aligned
            // environment). An unclosed `$$` stays literal text: while a
            // reply is streaming (or if it was interrupted mid-block),
            // the delimiters and TeX source remain readable instead of
            // turning into an empty or half-parsed math block.
            //
            // Text after the closing `$$` on the same line is not part
            // of the math: it is rewritten into the current line and
            // reprocessed as its own block, so `$$x^2$$ trailing`
            // yields a math block followed by a paragraph, not a lost
            // explanation.
            if trimmed.hasPrefix("$$") {
                let first = String(trimmed.dropFirst(2))
                if let end = first.range(of: "$$") {
                    // Single-line `$$...$$`, possibly with trailing text.
                    blocks.append(.displayMath(source: String(first[first.startIndex..<end.lowerBound])
                        .trimmingCharacters(in: .whitespacesAndNewlines)))
                    let tail = String(first[end.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if tail.isEmpty {
                        index += 1
                    } else {
                        lines[index] = tail
                    }
                    continue
                }
                // Multi-line: read following lines until the closing `$$`.
                var parts = [first]
                var scan = index + 1
                var closingLine: Int?
                var tail = ""
                while scan < lines.count {
                    let next = lines[scan]
                    if let end = next.range(of: "$$") {
                        parts.append(String(next[next.startIndex..<end.lowerBound]))
                        tail = String(next[end.upperBound...]).trimmingCharacters(in: .whitespaces)
                        closingLine = scan
                        break
                    }
                    parts.append(next)
                    scan += 1
                }
                guard let closingLine else {
                    // No closing `$$` yet: keep the exact raw text as a
                    // literal paragraph so nothing disappears while tokens
                    // arrive or in an interrupted/failed reply.
                    let raw = lines[index...].joined(separator: "\n")
                    blocks.append(.paragraph(runs: [MarkdownRun(text: raw)]))
                    index = lines.count
                    continue
                }
                blocks.append(.displayMath(source: parts.joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)))
                if tail.isEmpty {
                    index = closingLine + 1
                } else {
                    lines[closingLine] = tail
                    index = closingLine
                }
                continue
            }

            // Standalone horizontal rule. Fenced code was consumed above,
            // so `---` inside a fence stays literal code.
            if isHorizontalRule(trimmed) {
                blocks.append(.horizontalRule)
                index += 1
                continue
            }

            // Heading.
            if let (level, content) = headingParts(of: trimmed) {
                blocks.append(.heading(level: level, runs: parseInline(content)))
                index += 1
                continue
            }

            // Block quote: consecutive `>` lines group into one block.
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    guard candidate.hasPrefix(">") else { break }
                    var content = String(candidate.dropFirst())
                    if content.hasPrefix(" ") { content.removeFirst() }
                    quoteLines.append(content)
                    index += 1
                }
                let joined = quoteLines.joined(separator: " ")
                blocks.append(.quote(runs: parseInline(joined)))
                continue
            }

            // List: consecutive items of the same kind group into one block.
            // The first item's number is the list's start; later items
            // number sequentially from it.
            if let (ordered, number, _) = listItemParts(of: trimmed) {
                var items: [[MarkdownRun]] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    guard let (itemOrdered, _, itemContent) = listItemParts(of: candidate),
                          itemOrdered == ordered else { break }
                    items.append(parseInline(itemContent))
                    index += 1
                }
                blocks.append(.list(ordered: ordered, start: number ?? 1, items: items))
                continue
            }

            // Pipe-delimited table: a header row followed by a separator
            // row with the same number of cells. Until both are complete,
            // the input stays a readable paragraph (important streaming).
            if let (headerCells, alignments) = tableStart(lines: lines, startingAt: index) {
                var rowCells: [[String]] = []
                var next = index + 2
                while next < lines.count {
                    let candidate = lines[next]
                    let trimmedCandidate = candidate.trimmingCharacters(in: .whitespaces)
                    if trimmedCandidate.isEmpty { break }
                    guard let cells = tableCells(of: candidate) else { break }
                    rowCells.append(cells)
                    next += 1
                }
                // Preserve every cell a streaming/partial row contains; pad
                // short rows and expand columns only if a body row has more
                // cells than the header so no content is silently dropped.
                let columnCount = max(
                    headerCells.count,
                    rowCells.map(\.count).max() ?? 0
                )
                var header = headerCells.map { parseInline($0) }
                while header.count < columnCount { header.append([]) }
                var tableAlignments = alignments
                while tableAlignments.count < columnCount { tableAlignments.append(.none) }
                let rows = rowCells.map { cells -> [[MarkdownRun]] in
                    var row = cells.map { parseInline($0) }
                    while row.count < columnCount { row.append([]) }
                    return row
                }
                blocks.append(.table(
                    header: header,
                    rows: rows,
                    alignments: tableAlignments
                ))
                index = next
                continue
            }

            // Paragraph: consecutive lines that start no other block.
            var paragraphLines: [String] = []
            while index < lines.count {
                let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                if candidate.isEmpty
                    || candidate.hasPrefix("```")
                    || candidate.hasPrefix("$$")
                    || isHorizontalRule(candidate)
                    || headingParts(of: candidate) != nil
                    || candidate.hasPrefix(">")
                    || listItemParts(of: candidate) != nil
                    || tableStart(lines: lines, startingAt: index) != nil {
                    break
                }
                paragraphLines.append(lines[index])
                index += 1
            }
            if !paragraphLines.isEmpty {
                blocks.append(.paragraph(runs: parseInline(paragraphLines.joined(separator: "\n"))))
            }
        }
        return blocks
    }

    // MARK: - Line classification

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        trimmed.count >= 3 && trimmed.allSatisfy { $0 == "-" }
    }

    /// Splits a pipe-delimited row into trimmed cells. Outer pipes are
    /// optional; `\|` is kept as a literal pipe inside a cell rather than
    /// splitting the cell. Returns nil when the line has no unescaped pipe.
    private static func tableCells(of line: String) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        var cells: [String] = []
        var current = ""
        var escaped = false
        var sawPipe = false
        var endedWithPipe = false
        for character in trimmed {
            if escaped {
                if character == "|" {
                    current.append("|")
                } else {
                    current.append("\\")
                    current.append(character)
                }
                escaped = false
                endedWithPipe = false
                continue
            }
            if character == "\\" {
                escaped = true
                endedWithPipe = false
                continue
            }
            if character == "|" {
                sawPipe = true
                endedWithPipe = true
                cells.append(current)
                current = ""
                continue
            }
            endedWithPipe = false
            current.append(character)
        }
        if escaped { current.append("\\") }
        cells.append(current)
        guard sawPipe else { return nil }
        if trimmed.hasPrefix("|") && !cells.isEmpty {
            cells.removeFirst()
        }
        if endedWithPipe && !cells.isEmpty {
            cells.removeLast()
        }
        guard !cells.isEmpty else { return nil }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func tableAlignments(
        of line: String,
        expectedColumns: Int
    ) -> [MarkdownColumnAlignment]? {
        guard let cells = tableCells(of: line),
              cells.count == expectedColumns
        else { return nil }
        var alignments: [MarkdownColumnAlignment] = []
        for cell in cells {
            guard !cell.isEmpty else { return nil }
            let left = cell.hasPrefix(":")
            let right = cell.count > 1 && cell.hasSuffix(":")
            var hyphens = cell
            if left { hyphens.removeFirst() }
            if right { hyphens.removeLast() }
            guard !hyphens.isEmpty,
                  hyphens.allSatisfy({ $0 == "-" })
            else { return nil }
            switch (left, right) {
            case (true, true): alignments.append(.center)
            case (true, false): alignments.append(.left)
            case (false, true): alignments.append(.right)
            case (false, false): alignments.append(.none)
            }
        }
        return alignments
    }

    private static func tableStart(
        lines: [String],
        startingAt index: Int
    ) -> (headerCells: [String], alignments: [MarkdownColumnAlignment])? {
        guard index + 1 < lines.count,
              let headerCells = tableCells(of: lines[index]),
              let alignments = tableAlignments(
                  of: lines[index + 1],
                  expectedColumns: headerCells.count
              )
        else { return nil }
        return (headerCells, alignments)
    }

    private static func headingParts(of trimmed: String) -> (level: Int, content: String)? {
        var level = 0
        for character in trimmed {
            if character == "#" { level += 1 } else { break }
        }
        guard (1...6).contains(level) else { return nil }
        let rest = trimmed.dropFirst(level)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        let content = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
        guard !content.isEmpty else { return nil }
        return (level, content)
    }

    private static func listItemParts(of trimmed: String) -> (ordered: Bool, number: Int?, content: String)? {
        // Unordered: `-`, `*`, or `+` followed by whitespace.
        if let marker = trimmed.first, marker == "-" || marker == "*" || marker == "+" {
            let rest = trimmed.dropFirst()
            guard rest.first == " " || rest.first == "\t" else { return nil }
            let content = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
            guard !content.isEmpty else { return nil }
            return (false, nil, content)
        }
        // Ordered: digits followed by `.` or `)` and whitespace. The
        // number is kept so a list starting at e.g. 3 keeps its start.
        // Accumulate with saturation at Int.max: model output may write
        // a digit string far beyond Int's range, and that must neither
        // reject the item nor let a later `start + index` trap.
        var digits = ""
        for character in trimmed {
            if character.isNumber { digits.append(character) } else { break }
        }
        guard !digits.isEmpty else { return nil }
        var number = 0
        for character in digits {
            guard let digit = character.wholeNumberValue else { return nil }
            number = number > (Int.max - digit) / 10 ? Int.max : number * 10 + digit
        }
        let rest = trimmed.dropFirst(digits.count)
        guard rest.first == "." || rest.first == ")" else { return nil }
        let afterMarker = rest.dropFirst()
        guard afterMarker.first == " " || afterMarker.first == "\t" else { return nil }
        let content = String(afterMarker.dropFirst()).trimmingCharacters(in: .whitespaces)
        guard !content.isEmpty else { return nil }
        return (true, number, content)
    }

    // MARK: - Inline parsing

    /// Parses `**bold**`, `*italic*`, `` `code` ``, and `$...$` math
    /// (single line only). Unbalanced markers are emitted as literal
    /// text. Math inside code spans is never extracted.
    static func parseInline(_ text: String) -> [MarkdownRun] {
        let chars = Array(text)
        var runs: [MarkdownRun] = []
        var plain = ""

        func flushPlain() {
            if !plain.isEmpty {
                runs.append(MarkdownRun(text: plain))
                plain = ""
            }
        }

        var i = 0
        while i < chars.count {
            // Bold: `**...**`
            if i + 1 < chars.count, chars[i] == "*", chars[i + 1] == "*" {
                if let close = findMarker(chars, from: i + 2, marker: "**") {
                    flushPlain()
                    let inner = String(chars[(i + 2)..<close])
                    for var run in parseInline(inner) {
                        run.bold = true
                        runs.append(run)
                    }
                    i = close + 2
                    continue
                }
                // Unbalanced: keep the marker literal and move on.
                plain.append(contentsOf: "**")
                i += 2
                continue
            }
            // Inline code: `` `...` `` (content taken verbatim).
            if chars[i] == "`" {
                if let close = findMarker(chars, from: i + 1, marker: "`") {
                    flushPlain()
                    let inner = String(chars[(i + 1)..<close])
                    runs.append(MarkdownRun(text: inner, code: true))
                    i = close + 1
                    continue
                }
                plain.append("`")
                i += 1
                continue
            }
            // Inline math: `$...$` on the same line. A `$` opens math
            // only when followed by non-space, and closes only when
            // preceded by non-space and followed by non-digit; `\$` is
            // always a literal dollar. This keeps currency amounts like
            // "$100 and saves $20." out of math while ordinary `$x$`
            // still typesets. `$$` is display math, handled at block
            // level, so a lone `$` with no valid closing partner on the
            // line stays literal.
            if chars[i] == "$" {
                if i + 1 < chars.count, chars[i + 1] == "$" {
                    plain.append("$")
                    i += 1
                    continue
                }
                // An escaped `\$` is a literal dollar sign, never a delimiter.
                if i > 0, chars[i - 1] == "\\" {
                    plain.append("$")
                    i += 1
                    continue
                }
                // An opening `$` must be followed by non-space, and a
                // closing `$` must be preceded by non-space and followed
                // by non-digit.
                if i + 1 < chars.count, isMathSpace(chars[i + 1]) {
                    plain.append("$")
                    i += 1
                    continue
                }
                // Search for the closing `$`, skipping escaped characters so
                // a `\$` inside the math is a literal dollar that stays in
                // the source instead of ending the span early. `$x + \$y$`
                // therefore typesets `x + \$y` rather than closing at the
                // escaped dollar and leaving `y$` behind.
                var j = i + 1
                while j < chars.count, chars[j] != "\n" {
                    if chars[j] == "\\" {
                        // A backslash escapes the next character, so it can
                        // never be a delimiter; skip past the escaped pair.
                        // Never step over a newline: inline math stays on
                        // one line.
                        j += (j + 1 < chars.count && chars[j + 1] != "\n") ? 2 : 1
                        continue
                    }
                    if chars[j] == "$" {
                        break
                    }
                    j += 1
                }
                if j < chars.count, chars[j] == "$", j > i + 1,
                   isMathClose(chars, at: j) {
                    flushPlain()
                    let inner = String(chars[(i + 1)..<j])
                    runs.append(MarkdownRun(text: inner, math: inner))
                    i = j + 1
                    continue
                }
                plain.append("$")
                i += 1
                continue
            }
            // Italic: `*...*`
            if chars[i] == "*" {
                if let close = findMarker(chars, from: i + 1, marker: "*") {
                    flushPlain()
                    let inner = String(chars[(i + 1)..<close])
                    for var run in parseInline(inner) {
                        run.italic = true
                        runs.append(run)
                    }
                    i = close + 1
                    continue
                }
                plain.append("*")
                i += 1
                continue
            }
            plain.append(chars[i])
            i += 1
        }
        flushPlain()
        return runs
    }

    private static func findMarker(_ chars: [Character], from start: Int, marker: String) -> Int? {
        let markerChars = Array(marker)
        guard markerChars.count == 1 || markerChars.count == 2 else { return nil }
        var j = start
        while j + markerChars.count <= chars.count {
            if markerChars.count == 1 {
                if chars[j] == markerChars[0] { return j }
            } else if chars[j] == markerChars[0], chars[j + 1] == markerChars[1] {
                return j
            }
            j += 1
        }
        return nil
    }

    /// True when `c` is a whitespace character. A `$` followed by
    /// whitespace cannot open a math span, which keeps currency amounts
    /// like "$100 and saves $20." out of math.
    private static func isMathSpace(_ c: Character) -> Bool {
        c == " " || c == "\t" || c == "\n" || c == "\r"
    }

    /// True when the `$` at `chars[j]` can close a math span. A closing
    /// `$` must be preceded by non-space (so the math has content right
    /// before it) and must not be followed by a digit (so a currency
    /// amount like "$20." keeps its dollar literal instead of pairing
    /// with an earlier `$`).
    private static func isMathClose(_ chars: [Character], at j: Int) -> Bool {
        if j > 0, isMathSpace(chars[j - 1]) { return false }
        if j + 1 < chars.count, chars[j + 1].isNumber { return false }
        return true
    }
}
