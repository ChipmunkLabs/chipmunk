import AppKit
import Foundation

/// Display-only temporary attributes over native text layout. Neither source
/// bytes, NSTextStorage attributes, nor the undo stack is modified.
@MainActor
enum CodingDraftSyntax {
    static let maximumRenderedTokens = 4_000

    static func clear(_ editor: NSTextView) {
        let length = (editor.string as NSString).length
        if length > 0 { editor.layoutManager?.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: length)) }
    }

    /// The captured exact text and line map must match the live draft before
    /// any old token ranges are applied. AppKit's find/background attributes
    /// are intentionally left untouched.
    static func apply(_ document: CodingSyntaxColor.Document, text: String, lines: [String],
                      dark: Bool, editor: NSTextView) -> Bool {
        guard editor.string.utf8.elementsEqual(text.utf8), let manager = editor.layoutManager else { return false }
        let map = CodingDraftLineMap(text), length = (text as NSString).length
        guard lines.count == map.count else { clear(editor); return false }
        clear(editor)
        var rendered = 0, partial = document.partial
        for lineNumber in document.lines.keys.sorted() {
            guard (1...map.count).contains(lineNumber), let tokens = document.lines[lineNumber] else { continue }
            let line = lines[lineNumber - 1], start = map.starts[lineNumber - 1]
            for token in tokens {
                if rendered == maximumRenderedTokens { partial = true; return partial }
                guard Range(token.range, in: line) != nil,
                      token.range.location >= 0, NSMaxRange(token.range) <= (line as NSString).length else { continue }
                let range = NSRange(location: start + token.range.location, length: token.range.length)
                guard NSMaxRange(range) <= length else { continue }
                let accent = token.kind.accent(dark: dark)
                let color = NSColor(srgbRed: CGFloat(accent.red) / 255, green: CGFloat(accent.green) / 255,
                                    blue: CGFloat(accent.blue) / 255, alpha: 1)
                manager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range)
                rendered += 1
            }
        }
        return partial
    }
}
