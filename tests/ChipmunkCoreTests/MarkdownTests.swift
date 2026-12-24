import Testing
import Foundation
@testable import ChipmunkCore

struct MarkdownTests {
    private func makeStore() -> (SessionStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chipmunk-tests-\(UUID().uuidString)", isDirectory: true)
        return (SessionStore(directory: dir), dir)
    }
    private func cleanup(_ dir: URL) {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - Structure parsing

    @Test func greenTheoremStyleSampleParsesStructure() {
        // Sanitized sample mirroring the feature set of a real reply:
        // headings, bold (including bold containing LaTeX), a block
        // quote, a bullet list, numbered bold steps, and LaTeX that
        // must stay visible as text.
        let sample = #"""
        Green's Theorem turns a **line integral** into a **double integral**.

        ### 1. The theorem

        Write the line integral as
        $$\oint_C P(x,y)\,dx + Q(x,y)\,dy$$

        > Remember: $Q_x - P_y$. $Q$ first.

        * **$Q_x - P_y = 0$:** Then the closed integral is $0$.
        * **Curve not closed:** Green's Theorem requires a closed curve.

        **1. Identify $P$ and $Q$.**
        **2. Check orientation.** Counterclockwise $\to$ use $+$ sign.
        """#
        let blocks = MarkdownParser.parse(sample)
        #expect(blocks.count == 7)

        // Paragraph with two bold runs.
        guard case .paragraph(let firstRuns) = blocks[0] else {
            Issue.record("expected first block to be a paragraph")
            return
        }
        #expect(firstRuns.contains(MarkdownRun(text: "line integral", bold: true)))
        #expect(firstRuns.contains(MarkdownRun(text: "double integral", bold: true)))

        // Heading level 3.
        guard case .heading(let level, let headingRuns) = blocks[1] else {
            Issue.record("expected heading block")
            return
        }
        #expect(level == 3)
        #expect(headingRuns == [MarkdownRun(text: "1. The theorem")])

        // "Write the line integral as" stays a paragraph, and the
        // display math becomes its own block, keeping the TeX source.
        guard case .paragraph(let leadRuns) = blocks[2] else {
            Issue.record("expected lead-in paragraph")
            return
        }
        #expect(leadRuns.map(\.text).joined() == "Write the line integral as")

        guard case .displayMath(let mathSource) = blocks[3] else {
            Issue.record("expected display math block")
            return
        }
        #expect(mathSource == #"\oint_C P(x,y)\,dx + Q(x,y)\,dy"#)

        // Block quote: inline math becomes a math run, plain text
        // stays text.
        guard case .quote(let quoteRuns) = blocks[4] else {
            Issue.record("expected quote block")
            return
        }
        #expect(quoteRuns.contains(MarkdownRun(text: "Remember: ", math: nil)))
        #expect(quoteRuns.contains(MarkdownRun(text: "Q_x - P_y", math: "Q_x - P_y")))
        #expect(quoteRuns.contains(MarkdownRun(text: ". ", math: nil)))
        #expect(quoteRuns.contains(MarkdownRun(text: "Q", math: "Q")))
        #expect(quoteRuns.last?.text == " first.")

        // Bullet list: two items, first item starts with a bold math run.
        guard case .list(let ordered, let start, let items) = blocks[5] else {
            Issue.record("expected list block")
            return
        }
        #expect(ordered == false)
        #expect(start == 1)
        #expect(items.count == 2)
        #expect(items[0].first == MarkdownRun(text: "Q_x - P_y = 0", bold: true, math: "Q_x - P_y = 0"))

        // Numbered bold steps parse as bold runs in the final paragraph.
        guard case .paragraph(let stepsRuns) = blocks[6] else {
            Issue.record("expected steps paragraph")
            return
        }
        // The math inside the bold steps becomes math runs (still bold).
        #expect(stepsRuns.contains(MarkdownRun(text: "1. Identify ", bold: true)))
        #expect(stepsRuns.contains(MarkdownRun(text: "P", bold: true, math: "P")))
        #expect(stepsRuns.contains(MarkdownRun(text: "2. Check orientation.", bold: true)))
    }

    @Test func fencedCodeBlockCapturesLanguageAndVerbatimContent() {
        let input = #"""
        Here is code:

        ```swift
        let x = "**not bold**"
        ```

        After.
        """#
        let blocks = MarkdownParser.parse(input)
        #expect(blocks.count == 3)
        guard case .codeBlock(let language, let code) = blocks[1] else {
            Issue.record("expected a code block")
            return
        }
        #expect(language == "swift")
        // Markers inside a fence are not parsed as inline markup.
        #expect(code == #"let x = "**not bold**""#)

        // An unclosed fence becomes a code block with what was seen.
        let unclosed = MarkdownParser.parse("```\nlet a = 1")
        #expect(unclosed == [.codeBlock(language: nil, code: "let a = 1")])

        // Code lines are verbatim: leading whitespace and LaTeX-looking
        // text are not trimmed or parsed as inline markup.
        let verbatim = MarkdownParser.parse("```\n  indented $x^2$ and **bold**\n```")
        #expect(verbatim == [.codeBlock(language: nil, code: "  indented $x^2$ and **bold**")])
    }

    @Test func orderedListGroupsItems() {
        let blocks = MarkdownParser.parse("1. First\n2. Second\n\nPlain.")
        #expect(blocks.count == 2)
        guard case .list(let ordered, let start, let items) = blocks[0] else {
            Issue.record("expected ordered list")
            return
        }
        #expect(ordered == true)
        #expect(start == 1)
        #expect(items.count == 2)
        #expect(items[0] == [MarkdownRun(text: "First")])
        #expect(items[1] == [MarkdownRun(text: "Second")])
    }

    @Test func orderedListPreservesStartingNumber() {
        // A list starting at 3 must not be renumbered from 1, and
        // later items number sequentially from the start.
        let blocks = MarkdownParser.parse("3. Third\n4. Fourth\n\nPlain.")
        #expect(blocks.count == 2)
        guard case .list(let ordered, let start, let items) = blocks[0] else {
            Issue.record("expected ordered list")
            return
        }
        #expect(ordered == true)
        #expect(start == 3)
        #expect(items.count == 2)
        #expect(items[0] == [MarkdownRun(text: "Third")])
        #expect(items[1] == [MarkdownRun(text: "Fourth")])

        // The `)` delimiter keeps the number too.
        let paren = MarkdownParser.parse("5) Fifth")
        #expect(paren == [.list(ordered: true, start: 5, items: [[MarkdownRun(text: "Fifth")]])])
    }

    @Test func orderedListStartSaturatesInsteadOfOverflowing() {
        // Regression: a start beyond Int.max (26 digits, as a model
        // might emit) used to fail `Int(digits)` and drop the item,
        // and a start of exactly Int.max trapped in `start + index`
        // when a second item rendered. The start now saturates at
        // Int.max instead of rejecting the item or trapping.
        let huge = String(repeating: "9", count: 26)
        let blocks = MarkdownParser.parse("\(huge). First\n1. Second")
        #expect(blocks.count == 1)
        guard case .list(let ordered, let start, let items) = blocks[0] else {
            Issue.record("expected ordered list")
            return
        }
        #expect(ordered == true)
        #expect(start == Int.max)
        #expect(items.count == 2)
        #expect(items[0] == [MarkdownRun(text: "First")])
        #expect(items[1] == [MarkdownRun(text: "Second")])

        // Normal starts are unaffected.
        guard case .list(_, let normalStart, _) = MarkdownParser.parse("3. Third").first else {
            Issue.record("expected ordered list")
            return
        }
        #expect(normalStart == 3)
    }

    @Test func emptyInputYieldsNoBlocks() {
        #expect(MarkdownParser.parse("") == [])
        #expect(MarkdownParser.parse("   \n\n") == [])
    }

    @Test func pipeDelimitedTableParsesHeaderSeparatorRowsAndInlineContent() {
        let markdown = #"""
        | Item | Details | Math |
        | :--- | :---: | ---: |
        | **Area** | `code` and \| pipe | $x^2$ |
        | Second | plain | $\frac{a}{b}$ |
        """#
        let blocks = MarkdownParser.parse(markdown)
        #expect(blocks.count == 1)
        guard case .table(let header, let rows, let alignments) = blocks[0] else {
            Issue.record("expected a table block")
            return
        }
        #expect(header == [
            [MarkdownRun(text: "Item")],
            [MarkdownRun(text: "Details")],
            [MarkdownRun(text: "Math")],
        ])
        #expect(alignments == [.left, .center, .right])
        #expect(rows.count == 2)
        #expect(rows[0][0] == [MarkdownRun(text: "Area", bold: true)])
        #expect(rows[0][1] == [
            MarkdownRun(text: "code", code: true),
            MarkdownRun(text: " and | pipe"),
        ])
        #expect(rows[0][2] == [MarkdownRun(text: "x^2", math: "x^2")])
        #expect(rows[1][0] == [MarkdownRun(text: "Second")])
        #expect(rows[1][1] == [MarkdownRun(text: "plain")])
        #expect(rows[1][2] == [
            MarkdownRun(text: #"\frac{a}{b}"#, math: #"\frac{a}{b}"#),
        ])

        // Outer pipes are optional; a following non-table line ends the table.
        let noOuterPipes = MarkdownParser.parse(
            "A | B\n--- | ---:\n1 | 2\nAfter table"
        )
        #expect(noOuterPipes.count == 2)
        guard case .table(let simpleHeader, let simpleRows, let simpleAlignments) = noOuterPipes[0] else {
            Issue.record("expected simple table")
            return
        }
        #expect(simpleHeader == [
            [MarkdownRun(text: "A")],
            [MarkdownRun(text: "B")],
        ])
        #expect(simpleAlignments == [.none, .right])
        #expect(simpleRows == [
            [[MarkdownRun(text: "1")], [MarkdownRun(text: "2")]],
        ])
        #expect(noOuterPipes[1] == .paragraph(runs: [MarkdownRun(text: "After table")]))
    }

    @Test func horizontalRuleParsesStandaloneButNotInsideCodeFences() {
        #expect(MarkdownParser.parse("---") == [.horizontalRule])
        #expect(MarkdownParser.parse("----") == [.horizontalRule])
        #expect(MarkdownParser.parse("Before.\n\n---\n\nAfter.") == [
            .paragraph(runs: [MarkdownRun(text: "Before.")]),
            .horizontalRule,
            .paragraph(runs: [MarkdownRun(text: "After.")]),
        ])
        #expect(MarkdownParser.parse("a --- b") == [
            .paragraph(runs: [MarkdownRun(text: "a --- b")]),
        ])

        let fenced = MarkdownParser.parse("```markdown\n---\n```")
        #expect(fenced == [.codeBlock(language: "markdown", code: "---")])
        #expect(!fenced.contains(.horizontalRule))

        let fencedTable = MarkdownParser.parse("```\n| A | B |\n| --- | --- |\n```")
        #expect(fencedTable == [
            .codeBlock(
                language: nil,
                code: "| A | B |\n| --- | --- |"
            ),
        ])

        // An unclosed fence still keeps its dashes literal while streaming.
        let unclosed = MarkdownParser.parse("```\n---\nnot closed")
        #expect(unclosed == [.codeBlock(language: nil, code: "---\nnot closed")])
        #expect(!unclosed.contains(.horizontalRule))
    }

    @Test func incompleteTableInputStaysReadableWhileStreaming() {
        #expect(MarkdownParser.parse("| A | B |") == [
            .paragraph(runs: [MarkdownRun(text: "| A | B |")]),
        ])
        #expect(MarkdownParser.parse("| A | B |\n| --- |") == [
            .paragraph(runs: [MarkdownRun(text: "| A | B |\n| --- |")]),
        ])
        #expect(MarkdownParser.parse("| A | B |\n| --- | --- |") == [
            .table(
                header: [
                    [MarkdownRun(text: "A")],
                    [MarkdownRun(text: "B")],
                ],
                rows: [],
                alignments: [.none, .none]
            ),
        ])
        // A row still streaming keeps its seen cell and pads missing cells.
        #expect(MarkdownParser.parse("| A | B |\n| --- | --- |\n| 1 |") == [
            .table(
                header: [
                    [MarkdownRun(text: "A")],
                    [MarkdownRun(text: "B")],
                ],
                rows: [
                    [[MarkdownRun(text: "1")], []],
                ],
                alignments: [.none, .none]
            ),
        ])
        // Extra cells are preserved by expanding columns rather than dropped.
        #expect(MarkdownParser.parse("| A | B |\n| --- | --- |\n| 1 | 2 | 3 |") == [
            .table(
                header: [
                    [MarkdownRun(text: "A")],
                    [MarkdownRun(text: "B")],
                    [],
                ],
                rows: [
                    [
                        [MarkdownRun(text: "1")],
                        [MarkdownRun(text: "2")],
                        [MarkdownRun(text: "3")],
                    ],
                ],
                alignments: [.none, .none, .none]
            ),
        ])

        let sample = #"""
        Before

        | Name | Value |
        | --- | --- |
        | **Area** | $x^2$ |
        | Plain | two |

        ---

        After
        """#
        let characters = Array(sample)
        for length in 0...characters.count {
            let prefix = String(characters[0..<length])
            let blocks = MarkdownParser.parse(prefix)
            if !prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                #expect(!blocks.isEmpty, "prefix of length \(length) produced no blocks")
            }
        }
        let complete = MarkdownParser.parse(sample)
        #expect(complete.contains(.horizontalRule))
        #expect(complete.contains { block in
            if case .table(_, let rows, _) = block {
                return rows.count == 2
            }
            return false
        })
    }

    // MARK: - Inline parsing

    @Test func unbalancedMarkersStayLiteral() {
        let runs = MarkdownParser.parseInline("**unclosed and *lone")
        #expect(runs == [MarkdownRun(text: "**unclosed and *lone")])

        let blocks = MarkdownParser.parse("**unclosed")
        #expect(blocks == [.paragraph(runs: [MarkdownRun(text: "**unclosed")])])
    }

    @Test func inlineMathBecomesMathRun() {
        let runs = MarkdownParser.parseInline(#"$P\,dx+Q\,dy$"#)
        #expect(runs == [MarkdownRun(text: #"P\,dx+Q\,dy"#, math: #"P\,dx+Q\,dy"#)])

        // Unclosed `$` stays literal.
        #expect(MarkdownParser.parseInline("cost is $5") == [MarkdownRun(text: "cost is $5")])

        // Math inside a code span is never extracted.
        let codeRuns = MarkdownParser.parseInline("Use `$x^2$` here.")
        #expect(codeRuns.contains(MarkdownRun(text: "$x^2$", code: true)))
        #expect(!codeRuns.contains(where: { $0.math != nil }))
    }

    @Test func displayMathBlockExtraction() {
        let blocks = MarkdownParser.parse("Before.\n\n$$x^2 + y^2 = 1$$\n\nAfter.")
        #expect(blocks.count == 3)
        #expect(blocks[1] == .displayMath(source: "x^2 + y^2 = 1"))

        // Multi-line display math (an aligned environment) keeps its
        // newlines and `\\` row separators.
        let aligned = MarkdownParser.parse("$$\\begin{aligned}\na &= b \\\\\nc &= d\n\\end{aligned}$$")
        #expect(aligned == [.displayMath(source: "\\begin{aligned}\na &= b \\\\\nc &= d\n\\end{aligned}")])
    }

    @Test func unclosedDisplayMathStaysLiteralWhileStreaming() {
        // An opening `$$` with no closing delimiter yet must not turn into
        // an empty or half-parsed math block: the raw delimiters and TeX
        // remain visible and readable.
        let justDelimiter = MarkdownParser.parse("$$")
        #expect(justDelimiter == [.paragraph(runs: [MarkdownRun(text: "$$")])])

        let partial = MarkdownParser.parse("Before.\n\n$$\nx^2 + y^2")
        #expect(partial == [
            .paragraph(runs: [MarkdownRun(text: "Before.")]),
            .paragraph(runs: [MarkdownRun(text: "$$\nx^2 + y^2")]),
        ])

        // Once the closing delimiter arrives, the same text becomes display math.
        let closed = MarkdownParser.parse("Before.\n\n$$\nx^2 + y^2\n$$")
        #expect(closed == [
            .paragraph(runs: [MarkdownRun(text: "Before.")]),
            .displayMath(source: "x^2 + y^2"),
        ])
    }

    @Test func streamingPrefixesRemainReadableAndNeverTrap() {
        let sample = #"""
        ### Title

        **Bold** and *italic* with `code` and $x^2$.

        $$
        \frac{a}{b}
        $$

        - item one
        - item two

        ```swift
        let x = 1
        ```
        """#
        // Every prefix a token stream can produce parses without trapping.
        let characters = Array(sample)
        for length in 0...characters.count {
            let prefix = String(characters[0..<length])
            let blocks = MarkdownParser.parse(prefix)
            // No non-blank prefix may silently vanish into no blocks.
            if !prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                #expect(!blocks.isEmpty, "prefix of length \(length) produced no blocks")
            }
        }

        // Incomplete inline markers stay literal until their closer arrives.
        #expect(MarkdownParser.parse("**bold") == [.paragraph(runs: [MarkdownRun(text: "**bold")])])
        #expect(MarkdownParser.parse("*italic") == [.paragraph(runs: [MarkdownRun(text: "*italic")])])
        #expect(MarkdownParser.parse("`code") == [.paragraph(runs: [MarkdownRun(text: "`code")])])
        #expect(MarkdownParser.parse("$x^2") == [.paragraph(runs: [MarkdownRun(text: "$x^2")])])
    }

    @Test func trailingTextAfterClosingDisplayMathStaysVisible() {
        // Single-line `$$...$$` with trailing text: the math block keeps
        // only the TeX, and the text after the closing `$$` becomes its
        // own paragraph instead of disappearing from the reply.
        let singleLine = MarkdownParser.parse("$$x^2$$ Explanation after math")
        #expect(singleLine == [
            .displayMath(source: "x^2"),
            .paragraph(runs: [MarkdownRun(text: "Explanation after math")]),
        ])

        // Multi-line display math with trailing text after the closing
        // `$$` on the last line keeps the explanation too.
        let multiLine = MarkdownParser.parse("$$\nx^2 + y^2 = 1\n$$ Explanation after math")
        #expect(multiLine == [
            .displayMath(source: "x^2 + y^2 = 1"),
            .paragraph(runs: [MarkdownRun(text: "Explanation after math")]),
        ])

        // A closing `$$` alone on its line still ends the math block and
        // the next line starts a fresh paragraph.
        let noTrailing = MarkdownParser.parse("$$x^2$$\nNext paragraph")
        #expect(noTrailing == [
            .displayMath(source: "x^2"),
            .paragraph(runs: [MarkdownRun(text: "Next paragraph")]),
        ])
    }

    @Test func currencyAndEscapedDollarsStayLiteral() {
        // Currency amounts must not be read as math: a `$` followed by a
        // digit that would close on a space stays literal, so both amounts
        // survive into the rendered reply.
        let currency = MarkdownParser.parseInline("It costs $100 and saves $20.")
        #expect(currency == [MarkdownRun(text: "It costs $100 and saves $20.")])

        // An escaped `\$` is always a literal dollar sign, never a delimiter.
        let escaped = MarkdownParser.parseInline(#"The price is \$100 exactly."#)
        #expect(escaped == [MarkdownRun(text: #"The price is \$100 exactly."#)])

        // Ordinary `$x$` math still typesets, and a currency `$` later on
        // the same line stays literal rather than pairing back.
        let mixed = MarkdownParser.parseInline("The value $x$ costs $100.")
        #expect(mixed == [
            MarkdownRun(text: "The value "),
            MarkdownRun(text: "x", math: "x"),
            MarkdownRun(text: " costs $100."),
        ])

        // A lone `$` with no closing partner on the line stays literal.
        #expect(MarkdownParser.parseInline("cost is $5") == [MarkdownRun(text: "cost is $5")])
    }

    @Test func escapedDollarInsideMathSpanStaysInSource() {
        // A `\$` inside a math span is an escaped dollar that stays in the
        // TeX source; it never closes the span, so the real closing `$`
        // after it still ends the math. `$x + \$y$` typesets `x + \$y`
        // rather than closing at the escaped dollar and leaving `y$` behind.
        let reviewer = MarkdownParser.parseInline(#"$x + \$y$"#)
        #expect(reviewer == [MarkdownRun(text: #"x + \$y"#, math: #"x + \$y"#)])

        // The escaped dollar need not be surrounded by spaces; the span
        // still closes at the next unescaped `$`.
        let adjacent = MarkdownParser.parseInline(#"$x\$y$"#)
        #expect(adjacent == [MarkdownRun(text: #"x\$y"#, math: #"x\$y"#)])

        // Text after the real closing `$` is plain text, not more math.
        let trailing = MarkdownParser.parseInline(#"The value $x + \$y$ and more."#)
        #expect(trailing == [
            MarkdownRun(text: "The value "),
            MarkdownRun(text: #"x + \$y"#, math: #"x + \$y"#),
            MarkdownRun(text: " and more."),
        ])

        // Two escaped dollars in one span both stay in the source.
        let doubled = MarkdownParser.parseInline(#"$a \$ b \$ c$"#)
        #expect(doubled == [MarkdownRun(text: #"a \$ b \$ c"#, math: #"a \$ b \$ c"#)])
    }

    @Test func inlineCodeIsLiteral() {
        let runs = MarkdownParser.parseInline("Use `**not bold**` here.")
        #expect(runs.contains(MarkdownRun(text: "**not bold**", code: true)))
        #expect(runs.first?.text == "Use ")
        #expect(runs.last?.text == " here.")
    }

    // MARK: - Storage: rendering never touches stored text

    @Test func markdownContentSurvivesStorageRoundTrip() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let content = "### Heading\n\n**bold** and $x^2$"
        let session = try await store.create()
        _ = try await store.appendAssistantMessage(to: session, content: content, state: .complete)
        let reopened = SessionStore(directory: dir)
        let loaded = try await reopened.load(id: session.id)
        #expect(loaded.messages.first?.content == content)
        // And the stored text still parses as Markdown.
        guard case .heading(let level, _) = MarkdownParser.parse(content).first else {
            Issue.record("stored content should parse as a heading")
            return
        }
        #expect(level == 3)
    }

    @Test func interruptedAndFailedMarkdownPersistRawText() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Partial markdown", model: "Test")
        let interrupted = "### Partial\n\n**bold** and $x^2$\n\n$$\n\\frac{a}{b}"
        let failed = "> quote with **bold**\n\n- item $y$"
        var updated = try await store.appendAssistantMessage(
            to: session, content: interrupted, state: .interrupted
        )
        updated = try await store.appendAssistantMessage(
            to: updated, content: failed, state: .failed
        )

        // A fresh store simulates an app relaunch after stop/failure.
        let reopened = SessionStore(directory: dir)
        let loaded = try await reopened.load(id: session.id)
        #expect(loaded.messages.count == 2)
        #expect(loaded.messages[0].state == .interrupted)
        #expect(loaded.messages[0].content == interrupted)
        #expect(loaded.messages[1].state == .failed)
        #expect(loaded.messages[1].content == failed)

        // Stored raw text still parses into the intended blocks on relaunch,
        // including literal raw text for the unclosed trailing display math.
        let blocks = MarkdownParser.parse(loaded.messages[0].content)
        #expect(blocks.contains(.heading(level: 3, runs: [MarkdownRun(text: "Partial")])))
        #expect(blocks.contains(.paragraph(runs: [MarkdownRun(text: "$$\n\\frac{a}{b}")])))
    }

    @Test func olderSessionFileWithMarkdownStillOpens() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let json = #"""
        {
          "createdAt": "2025-12-20T10:00:00Z",
          "id": "old-session-1",
          "messages": [
            {
              "at": "2025-12-20T10:01:00Z",
              "content": "### Heading\n\n**bold** and $x^2$",
              "id": "11111111-1111-1111-1111-111111111111",
              "position": 1,
              "role": "assistant",
              "state": "complete"
            }
          ],
          "model": "Opus 9.9",
          "nextEvent": 2,
          "schemaVersion": 1,
          "title": "Old",
          "updatedAt": "2025-12-20T10:01:00Z"
        }
        """#
        try Data(json.utf8).write(to: dir.appendingPathComponent("old-session-1.json"))
        let loaded = try await store.load(id: "old-session-1")
        #expect(loaded.schemaVersion == 1)
        #expect(loaded.messages.count == 1)
        #expect(loaded.messages.first?.content == "### Heading\n\n**bold** and $x^2$")
    }
}
