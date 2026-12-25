import Testing
import AppKit
@testable import ChipmunkApp

@MainActor
struct MathSelectionTests {
    @Test func copiedMathIncludesMarkdownDelimiters() {
        #expect(MathLatexCopy.text(source: "x^2 + y^2 = 1", display: false)
                == "$x^2 + y^2 = 1$")
        #expect(MathLatexCopy.text(
                    source: "\\int_0^1 x^2\\,dx = \\frac{1}{3}",
                    display: true
                ) == "$$\\int_0^1 x^2\\,dx = \\frac{1}{3}$$")
        #expect(MathLatexCopy.text(
                    source: "\\begin{aligned}\\na &= b \\\\\\\\nc &= d\\n\\end{aligned}",
                    display: true
                ) == "$$\\begin{aligned}\\na &= b \\\\\\\\nc &= d\\n\\end{aligned}$$")
    }

    @Test func selectingMathCopiesItsExactLatexSource() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.clearContents() }

        let view = SelectableMathView(frame: NSRect(x: 0, y: 0, width: 240, height: 40))
        view.pasteboard = pasteboard
        view.copyText = MathLatexCopy.text(source: "\\frac{a}{b}", display: false)
        #expect(!view.isFormulaSelected)

        view.selectAll(nil)
        #expect(view.isFormulaSelected)

        view.copy(nil)
        #expect(pasteboard.string(forType: .string) == "$\\frac{a}{b}$")
    }

    @Test func clickSelectAndCommandCCopyMathSource() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.clearContents() }

        let view = SelectableMathView(frame: NSRect(x: 0, y: 0, width: 240, height: 40))
        view.pasteboard = pasteboard
        view.copyText = "$$a^2 + b^2 = c^2$$"

        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
        view.mouseDown(with: click)
        #expect(view.isFormulaSelected)

        let copyKey = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: .command,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "c",
            charactersIgnoringModifiers: "c",
            isARepeat: false,
            keyCode: 8
        ))
        view.keyDown(with: copyKey)
        #expect(pasteboard.string(forType: .string) == "$$a^2 + b^2 = c^2$$")
    }

    @Test func contextMenuOffersCopyLatex() throws {
        let view = SelectableMathView(frame: NSRect(x: 0, y: 0, width: 240, height: 40))
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
        let menu = try #require(view.menu(for: event))
        let item = try #require(menu.items.first)
        #expect(item.title == "Copy LaTeX")
        #expect(item.target as? SelectableMathView === view)
        #expect(item.action == #selector(SelectableMathView.copy(_:)))
    }
}
