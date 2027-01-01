import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import ChipmunkApp

@MainActor
struct ComposerShortcutTests {
    private func token(_ text: String) -> ShortcutToken? {
        ShortcutToken.find(in: text, selection: NSRange(location: text.utf16.count, length: 0))
    }

    @Test func matchesCaretAndPreservesTextOnBothSides() throws {
        let prefix = "🌰 compare @Sa"
        let draft = prefix + " with the previous one"
        let selection = NSRange(location: prefix.utf16.count, length: 0)
        let token = try #require(ShortcutToken.find(in: draft, selection: selection))
        #expect(token.kind == .reference && token.query == "Sa")
        let output = try #require(token.replacing(in: draft, with: "@Sage"))
        #expect(output.0 == "🌰 compare @Sage with the previous one")
        #expect(output.1 == "🌰 compare @Sage".utf16.count)
        #expect(token.replacing(in: "different", with: "test") == nil)
        #expect(ShortcutToken.find(in: draft, selection: NSRange(location: 2, length: 5)) == nil)
        #expect(ShortcutToken.find(in: draft, selection: NSRange(location: 1, length: 0)) == nil)
    }

    @Test func addressesPathsAndQuotedCodeAreLiteral() {
        let fence = String(repeating: "\u{60}", count: 3)
        for literal in ["user@gmail", "/Users/name", "https://some", "a/b", "go /test", "> @Scout",
                        "  > @Sage", fence + "swift\n@Observed", "@@user", "A@S", "@A B"] {
            #expect(token(literal) == nil, "Unexpected suggestion for \(literal)")
        }
        #expect(token("🌰\n /ex")?.query == "ex")
        #expect(token("(@")?.kind == .reference)
        #expect(token(fence + "\ncode\n" + fence + "\n@")?.kind == .reference)
        #expect(WorkspaceCommand.typed(in: "/tests example") == .tests)
        #expect(WorkspaceCommand.typed(in: "/usr/bin") == nil)
        #expect(WorkspaceCommand.typed(in: "help /plan") == nil)
    }

    @Test func quoteIsPreviewedAndCannotRedirectAnAssignment() throws {
        let draft = "@Scout check @file"
        let id = UUID()
        let marker = try #require(token(draft))
        let reference = try ComposerReference(name: "File\n@Sage", content: "A\n@Sage \r@Unknown\u{2028}@Other",
                                              target: .room(id), original: draft, token: marker)
        let next = try reference.insertion(draft: draft, into: .room(id))
        let recipients = try MiniAssignment.recipients(for: next.0, in: MiniChip.starters)
        #expect(recipients.map(\.name) == ["Scout"])
        #expect(next.0.contains("> @Sage") && next.0.hasSuffix("\n\n"))
        #expect(throws: ComposerReference.Issue.changed) {
            try reference.insertion(draft: draft, into: .room(UUID()))
        }
        #expect(throws: ComposerReference.Issue.changed) {
            try reference.insertion(draft: draft + "!", into: .room(id))
        }
    }

    @Test func onlySelectedSmallTextFilesAreReadable() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Demo.swift")
        try Data("func run() {}".utf8).write(to: url)
        #expect(try ComposerReference.read(url) == "func run() {}")
        let link = dir.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: link, withDestinationURL: url)
        #expect(throws: ComposerReference.Issue.unsupported) { try ComposerReference.read(link) }
        #expect(throws: ComposerReference.Issue.sensitive) { try ComposerReference.read(dir.appendingPathComponent(".env.local")) }
        try Data([1,0,2]).write(to: url)
        #expect(throws: ComposerReference.Issue.unsupported) { try ComposerReference.read(url) }
        try Data(repeating: 32, count: 65_537).write(to: url)
        #expect(throws: ComposerReference.Issue.size) { try ComposerReference.read(url) }
    }

    private func drawSample(in context: CGContext, text: String) {
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 240))
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 40, nil)
        let attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
                          NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.textPosition = CGPoint(x: 35, y: 120)
        CTLineDraw(line, context)
    }

    @Test func localPDFImageAndMarkdownExtraction() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let pdf = dir.appendingPathComponent("Example.pdf")
        var bounds = CGRect(x: 0, y: 0, width: 640, height: 240)
        let pdfContext = try #require(CGContext(pdf as CFURL, mediaBox: &bounds, nil))
        for text in ["HELLO WORLD", "SECOND PAGE"] {
            pdfContext.beginPDFPage(nil)
            drawSample(in: pdfContext, text: text)
            pdfContext.endPDFPage()
        }
        pdfContext.closePDF()
        let extracted = try await ComposerReference.load(pdf)
        #expect(extracted.source == .pdf)
        #expect(extracted.text.contains("HELLO WORLD"))
        #expect(extracted.text.contains("SECOND PAGE"))

        let context = try #require(CGContext(data: nil, width: 640, height: 240, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        drawSample(in: context, text: "HELLO WORLD")
        let bitmap = try #require(context.makeImage())
        for (ext, type) in [("png", UTType.png.identifier), ("jpg", UTType.jpeg.identifier)] {
            let url = dir.appendingPathComponent("Example." + ext)
            let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
            CGImageDestinationAddImage(destination, bitmap, nil)
            #expect(CGImageDestinationFinalize(destination))
            let recognized = try await ComposerReference.load(url)
            #expect(recognized.source == .image)
            #expect(recognized.text.uppercased().contains("HELLO WORLD"))
            let draft = "@file"
            let marker = try #require(token(draft))
            let room = UUID()
            let reference = try ComposerReference(name: url.lastPathComponent, content: recognized.text,
                                                  target: .room(room), original: draft, token: marker, source: recognized.source)
            #expect(try reference.insertion(draft: draft, into: .room(room)).0.contains(ComposerReference.quoted(name: url.lastPathComponent, content: recognized.text)))
        }
        for ext in ["md", "log"] {
            let url = dir.appendingPathComponent("notes." + ext)
            try Data("# Local note".utf8).write(to: url)
            let result = try await ComposerReference.load(url)
            #expect(result.source == .text && result.text == "# Local note")
        }
    }

    @Test func fileReferencesRejectAncestorLinksSensitiveContentAndOversizedPDFs() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let nested = dir.appendingPathComponent("nested")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        let file = nested.appendingPathComponent("notes.log")
        try Data("-----BEGIN PRIVATE KEY-----".utf8).write(to: file)
        #expect(throws: ComposerReference.Issue.sensitive) { try ComposerReference.read(file) }
        try Data("plain".utf8).write(to: file)
        let link = dir.appendingPathComponent("linked")
        try fm.createSymbolicLink(at: link, withDestinationURL: nested)
        #expect(throws: ComposerReference.Issue.unsupported) {
            try ComposerReference.read(link.appendingPathComponent("notes.log"))
        }
        let pdf = dir.appendingPathComponent("too-many-pages.pdf")
        var bounds = CGRect(x: 0, y: 0, width: 640, height: 240)
        let context = try #require(CGContext(pdf as CFURL, mediaBox: &bounds, nil))
        for _ in 0..<31 {
            context.beginPDFPage(nil)
            drawSample(in: context, text: "HELLO WORLD")
            context.endPDFPage()
        }
        context.closePDF()
        #expect(throws: ComposerReference.Issue.documentSize) { try ComposerReference.read(pdf) }
        let cancelled = Task { try await ComposerReference.load(file) }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }

    @Test func suggestionsPreferExactMatchesAndWrap() throws {
        let all = ShortcutChoice.commands(palette: true)
        #expect(ShortcutChoice.filtered(all, by: "ARTIFACT").first?.id == .command(.artifact))
        #expect(ShortcutChoice.filtered(all, by: "compare").first?.id == .command(.compare))
        #expect(ShortcutList.move(0, count: 4, forward: false) == 3)
        #expect(ShortcutList.move(3, count: 4, forward: true) == 0)
        #expect(ShortcutList.move(3, count: 0, forward: true) == 0)
    }

    @Test func teamHandoffKeepsDraftAndCommandsDoNotSend() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        let router = WorkspaceRouter()
        model.draftPrompt = "Initial draft"
        let team = model.miniChips
        let first = try #require(team.members.first)
        team.draft = "Existing"
        team.select(first.id)
        team.draft = "Private"
        let direct = ShortcutChoice.references(model: model, team: true)
        #expect(!direct.contains { $0.id == .member(first.id) })
        #expect(model.stageMention(first.id, draft: "@Scout check"))
        #expect(team.draft == "Existing\n\n@Scout check")
        team.select(first.id)
        #expect(team.draft == "Private")
        router.perform(.compare, model: model)
        #expect(router.page == .review && model.codeReview.source == .compare)
        router.perform(.explain, model: model)
        #expect(router.page == .chat && model.draftPrompt.hasPrefix("Initial draft\n\nExplain"))
        #expect(!model.isGenerating && team.assignments.isEmpty)
    }
}
