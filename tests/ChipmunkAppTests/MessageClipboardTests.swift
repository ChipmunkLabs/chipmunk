import Testing
import AppKit
@testable import ChipmunkApp

struct MessageClipboardTests {
    @Test func copyWritesExactRawMessageTextAndReplacesPreviousClipboard() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.clearContents() }

        #expect(MessageClipboard.copy("first message", to: pasteboard))
        #expect(pasteboard.string(forType: .string) == "first message")

        let markdown = """
        Use **integration by parts**:

        $$\\int u\\,dv = uv - \\int v\\,du$$

        Keep spacing and line breaks intact.
        """
        #expect(MessageClipboard.copy(markdown, to: pasteboard))
        #expect(pasteboard.string(forType: .string) == markdown)
    }
}
