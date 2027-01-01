import AppKit
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingDraftSyntaxTests {
    @Test func nativeTemporaryColorsPreserveExactTextStorageUndoAndFindBackground() throws {
        _ = NSApplication.shared
        let text = "let value = \"café\"\r\n// 🐿️ draft comment\r\nreturn 42\n"
        let editor = CodingDraftTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 240))
        editor.isRichText = false; editor.allowsUndo = true; editor.string = text
        let manager = try #require(editor.layoutManager), storage = try #require(editor.textStorage)
        let highlight = NSRange(location: 0, length: 3)
        manager.addTemporaryAttribute(.backgroundColor, value: NSColor.yellow, forCharacterRange: highlight)
        let originalAttributes = storage.attributes(at: 0, effectiveRange: nil) as NSDictionary
        let before = editor.draftUndo.canUndo
        let lines = CodingSourceSearch.lines(text)
        let doc = try CodingSyntaxColor.tokenize(lines: lines, path: "Fixture.swift")
        #expect(!doc.lines.isEmpty && !CodingDraftSyntax.apply(doc, text: text, lines: lines, dark: false, editor: editor))
        #expect(editor.string.utf8.elementsEqual(text.utf8))
        #expect((storage.attributes(at: 0, effectiveRange: nil) as NSDictionary).isEqual(originalAttributes))
        #expect(editor.draftUndo.canUndo == before)
        let tokenColor = try #require(manager.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil) as? NSColor)
        let actual = try #require(tokenColor.usingColorSpace(.sRGB))
        let expected = CodingSyntaxColor.Kind.keyword.accent(dark: false)
        #expect(abs(actual.redComponent - CGFloat(expected.red) / 255) < 0.005)
        #expect(abs(actual.greenComponent - CGFloat(expected.green) / 255) < 0.005)
        #expect(abs(actual.blueComponent - CGFloat(expected.blue) / 255) < 0.005)
        #expect(actual.alphaComponent == 1)
        #expect((manager.temporaryAttribute(.backgroundColor, atCharacterIndex: 0, effectiveRange: nil) as? NSColor) == .yellow)
        CodingDraftSyntax.clear(editor)
        #expect(manager.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil) == nil)
        #expect((manager.temporaryAttribute(.backgroundColor, atCharacterIndex: 0, effectiveRange: nil) as? NSColor) == .yellow)
        editor.string = text + "// changed"
        #expect(!CodingDraftSyntax.apply(doc, text: text, lines: lines, dark: true, editor: editor))
        #expect(editor.string.utf8.elementsEqual((text + "// changed").utf8))
    }
}
