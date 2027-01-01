import Foundation
import Testing
@testable import ChipmunkApp

struct CodingDraftTextOperationsTests {
    @Test func cursorAndPhysicalLineMapPreserveCRLFCRUnicodeAndGraphemes() {
        let text = "a\r\n😀e\u{301}\rthird\u{2028}"
        let map = CodingDraftLineMap(text)
        #expect(map.count == 4 && map.starts == [0, 3, 8, 14])
        let cursor = CodingDraftCursor.position(text: text, selection: NSRange(location: 7, length: 0), map: map)
        #expect(cursor.line == 2 && cursor.column == 3 && cursor.lineCount == 4 && cursor.bytes == text.utf8.count)
        let halfSurrogate = CodingDraftCursor.position(text: text, selection: NSRange(location: 4, length: 0), map: map)
        #expect(halfSurrogate.line == 2 && halfSurrogate.column == 1)
        #expect(CodingDraftTextOperations.newlineKind(text) == .mixed)
        #expect(CodingDraftTextOperations.newlineKind("x\r\ny\r\n") == .crlf)
        #expect(CodingDraftTextOperations.newlineKind("x\ry\r") == .cr)
        #expect(CodingDraftTextOperations.newlineKind("x\ny\n") == .lf)
    }

    @Test func multilineIndentAndUnindentRoundTripExactMixedLineBytes() throws {
        let original = "a\r\n  b\rc\n"
        let selection = NSRange(location: 0, length: (original as NSString).length)
        let inserted = try #require(CodingDraftTextOperations.indent(text: original, selection: selection, style: .two, forward: true))
        let indented = try #require(inserted.applying(to: original))
        #expect(indented.utf8.elementsEqual("  a\r\n    b\r  c\n".utf8))
        let reverted = try #require(CodingDraftTextOperations.indent(text: indented, selection: inserted.selection, style: .two, forward: false))
        #expect(reverted.applying(to: indented)?.utf8.elementsEqual(original.utf8) == true)
        let caret = NSRange(location: 3, length: 0)
        let tab = try #require(CodingDraftTextOperations.indent(text: original, selection: caret, style: .tab, forward: true))
        #expect(tab.applying(to: original)?.utf8.elementsEqual("a\r\n\t  b\rc\n".utf8) == true)
    }

    @Test func nativeReturnCarriesOnlyIndentAndCurrentTerminator() throws {
        let original = "    value\r\nnext"
        let insertion = try #require(CodingDraftTextOperations.newline(text: original, selection: NSRange(location: 9, length: 0), preferred: .lf))
        #expect(insertion.replacement.utf8.elementsEqual("\r\n    ".utf8))
        #expect(insertion.applying(to: original)?.utf8.elementsEqual("    value\r\n    \r\nnext".utf8) == true)
        let end = try #require(CodingDraftTextOperations.newline(text: original, selection: NSRange(location: (original as NSString).length, length: 0), preferred: .crlf))
        #expect(end.replacement == "\r\n")
        let unicode = "😀x"
        #expect(CodingDraftTextOperations.indent(text: unicode, selection: NSRange(location: 1, length: 0), style: .two, forward: true) == nil)
        #expect(CodingDraftTextOperations.newline(text: "a\r\nb", selection: NSRange(location: 2, length: 0), preferred: .crlf) == nil)
    }
}
