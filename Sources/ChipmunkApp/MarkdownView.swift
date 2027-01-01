import SwiftUI
import Foundation
import AppKit
import ChipmunkCore

/// Renders an assistant reply as Markdown: headings, bold, lists,
/// quotes, code blocks, pipe-delimited tables, horizontal rules, and
/// typeset `$...$` / `$$...$$` math. Used for completed, interrupted,
/// failed, and in-flight replies; the stored message text is never
/// modified — this view only formats what is already present.
struct MarkdownView: View, Equatable {
    let content: String
    @AppStorage(WorkspaceReadingSize.key) private var reading = WorkspaceReadingSize.standard

    static nonisolated func == (lhs: Self, rhs: Self) -> Bool { lhs.content.utf8.elementsEqual(rhs.content.utf8) }

    var body: some View {
        let blocks = MarkdownParseCache.blocks(for: content)
        if blocks.isEmpty {
            Text(content)
                .font(.system(size: reading.pointSize))
            .lineSpacing(reading.lineSpacing)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    blockView(block)
                }
            }
            .font(.system(size: reading.pointSize))
            .lineSpacing(reading.lineSpacing)
        }
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let runs):
            inlineText(runs).font(headingFont(for: level))
        case .paragraph(let runs):
            inlineText(runs)
        case .quote(let runs):
            // Overlay, not an HStack shape: a bare Rectangle in a stack
            // reports a greedy height, which squeezed the content
            // following the quote (extra space below it, and a following
            // multi-line paragraph rendered short). The overlay sizes
            // the bar to the quote text instead.
            inlineText(runs).italic()
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.secondary)
                        .frame(width: 2)
                }
        case .list(let ordered, let start, let items):
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, itemRuns in
                    // Saturating addition: a start of Int.max with a
                    // second item must display Int.max, not trap.
                    let (number, overflow) = start.addingReportingOverflow(index)
                    HStack(alignment: .top, spacing: 6) {
                        Text(ordered ? "\(overflow ? Int.max : number)." : "•")
                            .foregroundStyle(.secondary)
                        // Wrap in a VStack so the item text wraps to the
                        // remaining width instead of truncating with an
                        // ellipsis in the HStack; continuation lines then
                        // align under the item text (hanging indent).
                        VStack(alignment: .leading) {
                            inlineText(itemRuns)
                        }
                    }
                }
            }
        case .codeBlock(let language, let code):
            VStack(alignment: .leading, spacing: 4) {
                if let language, !language.isEmpty {
                    Text(language)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Text(code)
                    .font(reading == .standard ? .body.monospaced() : .system(size: reading.pointSize, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        case .displayMath(let source):
            MathView(source: source, display: true)
                .frame(maxWidth: .infinity, alignment: .center)
        case .horizontalRule:
            Divider()
        case .table(let header, let rows, let alignments):
            tableView(header: header, rows: rows, alignments: alignments)
        }
    }

    private func headingFont(for level: Int) -> Font {
        if reading != .standard {
            let base: CGFloat
            switch level { case 1: base = 24; case 2: base = 21; case 3: base = 18; case 4: base = 16; default: base = 15 }
            return .system(size: base * reading.scale, weight: .semibold)
        }
        switch level {
        case 1: return .title
        case 2: return .title2
        case 3: return .title3
        case 4: return .headline
        default: return .body.bold()
        }
    }

    private func tableView(
        header: [[MarkdownRun]],
        rows: [[[MarkdownRun]]],
        alignments: [MarkdownColumnAlignment]
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            tableRow(header, alignments: alignments, isHeader: true)
                .background(Color.secondary.opacity(0.08))
            if !rows.isEmpty {
                Divider()
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    tableRow(row, alignments: alignments, isHeader: false)
                    if index < rows.count - 1 {
                        Divider().opacity(0.5)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
        )
    }

    private func tableRow(
        _ cells: [[MarkdownRun]],
        alignments: [MarkdownColumnAlignment],
        isHeader: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.offset) { index, runs in
                let alignment = index < alignments.count
                    ? alignments[index]
                    : .none
                inlineText(runs)
                    .fontWeight(isHeader ? .semibold : .regular)
                    .multilineTextAlignment(textAlignment(for: alignment))
                    .frame(
                        maxWidth: .infinity,
                        alignment: frameAlignment(for: alignment)
                    )
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
        }
    }

    private func frameAlignment(
        for alignment: MarkdownColumnAlignment
    ) -> Alignment {
        switch alignment {
        case .left, .none: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    private func textAlignment(
        for alignment: MarkdownColumnAlignment
    ) -> TextAlignment {
        switch alignment {
        case .left, .none: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    /// Renders inline runs as a flow of word-sized `Text` tokens and
    /// typeset math views. A single concatenated `Text` cannot typeset
    /// math (fractions, integral limits), so runs are tokenized at
    /// whitespace boundaries: math can then flow on the same line as
    /// the words before and after it, and wrapped lines break only at
    /// real spaces. Paragraphs without math stay one `Text`.
    @ViewBuilder
    private func inlineText(_ runs: [MarkdownRun]) -> some View {
        if runs.contains(where: { $0.math != nil }) {
            let pieces = buildInlinePieces(runs)
            FlowLayout(lineSpacing: 2) {
                ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                    switch piece.kind {
                    case .text(let text):
                        text.layoutValue(key: InlineFlowMetricsKey.self, value: piece.metrics)
                    case .math(let source):
                        MathView(source: source, display: false)
                            .layoutValue(key: InlineFlowMetricsKey.self, value: piece.metrics)
                    }
                }
            }
        } else {
            combinedText(runs)
        }
    }

    /// Concatenates runs that contain no math into one `Text`, keeping
    /// the paragraph selectable as a single block.
    private func combinedText(_ runs: [MarkdownRun]) -> Text {
        var result = Text("")
        for run in runs {
            guard run.math == nil else { continue }
            result = result + styledText(run.text, run: run)
        }
        return result
    }

    private func styledText(_ string: String, run: MarkdownRun) -> Text {
        var piece = Text(string)
        if run.bold { piece = piece.bold() }
        if run.italic { piece = piece.italic() }
        if run.code { piece = piece.font(reading == .standard ? .body.monospaced() : .system(size: reading.pointSize, design: .monospaced)) }
        return piece
    }

    /// Tokenizes inline runs into word pieces plus math pieces. The
    /// whitespace before each piece is carried as its width so the
    /// layout inserts natural word spacing (and drops spaces at line
    /// breaks), instead of placing uniform gaps around punctuation.
    private func buildInlinePieces(_ runs: [MarkdownRun]) -> [InlinePiece] {
        var pieces: [InlinePiece] = []
        var pendingSpace: CGFloat = 0
        var pendingLineBreak = false
        for run in runs {
            if let math = run.math {
                pieces.append(InlinePiece(
                    kind: .math(math),
                    metrics: InlineFlowMetrics(leadingSpace: pendingSpace,
                                               startsNewLine: pendingLineBreak)
                ))
                pendingSpace = 0
                pendingLineBreak = false
                continue
            }
            let width = spaceWidth(for: run)
            var word = ""
            func flushWord() {
                guard !word.isEmpty else { return }
                pieces.append(InlinePiece(
                    kind: .text(styledText(word, run: run)),
                    metrics: InlineFlowMetrics(leadingSpace: pendingSpace,
                                               startsNewLine: pendingLineBreak)
                ))
                pendingSpace = 0
                pendingLineBreak = false
                word = ""
            }
            for character in run.text {
                if character == "\n" {
                    flushWord()
                    pendingLineBreak = true
                    pendingSpace = 0
                } else if character == " " || character == "\t" {
                    flushWord()
                    // Code spans keep every space; prose collapses runs
                    // of spaces like Text does.
                    pendingSpace = run.code ? pendingSpace + width : max(pendingSpace, width)
                } else {
                    word.append(character)
                }
            }
            flushWord()
        }
        return pieces
    }

    /// Width of a space in the font SwiftUI uses for this run.
    private func spaceWidth(for run: MarkdownRun) -> CGFloat {
        let pointSize: CGFloat = reading.pointSize
        let base = NSFont.systemFont(ofSize: pointSize)
        let font: NSFont
        if run.code {
            font = NSFont.monospacedSystemFont(ofSize: pointSize, weight: .regular)
        } else if run.bold && run.italic {
            font = NSFontManager.shared.convert(base, toHaveTrait: [.boldFontMask, .italicFontMask])
        } else if run.bold {
            font = NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask)
        } else if run.italic {
            font = NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
        } else {
            font = base
        }
        return (" " as NSString).size(withAttributes: [.font: font]).width
    }

    private struct InlinePiece {
        enum Kind {
            case text(Text)
            case math(String)
        }
        let kind: Kind
        let metrics: InlineFlowMetrics
    }
}

/// Bounded cache of parsed blocks keyed by raw reply text. Streaming
/// updates and SwiftUI re-renders otherwise reparse the same Markdown
/// (including every earlier completed row) on each token.
private final class ParsedMarkdownBox {
    let blocks: [MarkdownBlock]

    init(_ blocks: [MarkdownBlock]) {
        self.blocks = blocks
    }
}

enum MarkdownParseCache {
    private static let cache: NSCache<NSString, ParsedMarkdownBox> = {
        let cache = NSCache<NSString, ParsedMarkdownBox>()
        cache.countLimit = 128
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    static func blocks(for content: String) -> [MarkdownBlock] {
        let key = content as NSString
        if let cached = cache.object(forKey: key) {
            return cached.blocks
        }
        let blocks = MarkdownParser.parse(content)
        // Approximate retained size; bounded by totalCostLimit so
        // streaming prefixes cannot grow memory without bound.
        let cost = content.utf8.count * 8 + blocks.count * 64 + 64
        cache.setObject(ParsedMarkdownBox(blocks), forKey: key, cost: cost)
        return blocks
    }
}

/// Whitespace metadata carried by each inline token into `FlowLayout`.
private struct InlineFlowMetrics: Equatable {
    var leadingSpace: CGFloat = 0
    var startsNewLine: Bool = false
}

private struct InlineFlowMetricsKey: LayoutValueKey {
    static let defaultValue = InlineFlowMetrics()
}

/// Lays out inline word and math tokens across rows, breaking only at
/// whitespace boundaries (or explicit newlines) and carrying each
/// token's leading space width. Rows are vertically centered so a
/// stacked fraction sits on the math axis of the surrounding text
/// instead of hanging from the row's top.
struct FlowLayout: Layout {
    /// Extra vertical spacing between wrapped lines. Zero matches the
    /// natural line pitch of SwiftUI `Text`; taller inline math expands
    /// only its own row.
    var lineSpacing: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = layoutRows(subviews: subviews, maxWidth: maxWidth)
        let gaps = CGFloat(max(rows.count - 1, 0))
        let height = rows.reduce(0) { $0 + $1.height } + lineSpacing * gaps
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = layoutRows(subviews: subviews, maxWidth: bounds.width)
        var y = bounds.minY
        for row in rows {
            for item in row.items {
                let childY = y + (row.height - item.size.height) / 2
                subviews[item.index].place(
                    at: CGPoint(x: bounds.minX + item.x, y: childY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: item.size.width, height: item.size.height)
                )
            }
            y += row.height + lineSpacing
        }
    }

    private struct RowItem {
        let index: Int
        let x: CGFloat
        let size: CGSize
    }

    private struct Row {
        var items: [RowItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func layoutRows(subviews: Subviews, maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        var hasContent = false
        func finishRow() {
            if hasContent {
                rows.append(current)
            }
            current = Row()
            hasContent = false
        }
        for index in subviews.indices {
            let subview = subviews[index]
            let metrics = subview[InlineFlowMetricsKey.self]
            let size = subview.sizeThatFits(ProposedViewSize(
                width: maxWidth.isFinite ? maxWidth : nil,
                height: nil
            ))
            if metrics.startsNewLine {
                finishRow()
            }
            if hasContent, current.width + metrics.leadingSpace + size.width > maxWidth {
                finishRow()
            }
            let gap = hasContent ? metrics.leadingSpace : 0
            current.items.append(RowItem(index: index, x: current.width + gap, size: size))
            current.width += gap + size.width
            current.height = max(current.height, size.height)
            hasContent = true
        }
        finishRow()
        return rows
    }
}
