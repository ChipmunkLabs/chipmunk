import Foundation
import Testing
@testable import ChipmunkApp

struct LineDiffTests {
    private static let sample = """
        diff --git a/App.swift b/App.swift
        --- a/App.swift
        +++ b/App.swift
        @@ -31,2 +42,3 @@ func compute()
         first()
        -let limit = 100
        +let limit = 105
        +return limit
        @@ -108,1 +120,1 @@
        -旧🧩
        +新🧩
        """

    @Test func splitAndUnifiedUseSourceCoordinatesAndCharacterHighlights() throws {
        let patch = try ReviewPatch(Self.sample)
        let diff = LineDiff(file: patch.files[0])
        let changes = diff.unified.filter { $0.line.changed }.map(\.line)
        #expect(changes.compactMap(\.old) == [32, 108])
        #expect(changes.compactMap(\.new) == [43, 44, 120])
        #expect(changes[0].emphasis == [14..<15])
        #expect(changes[1].emphasis == [14..<15])
        #expect(changes.last?.emphasis == [0..<1])
        let pairs = diff.split.filter(\.startsChange)
        #expect(pairs.count == 2)
        #expect(pairs.first?.paired?.id == changes[1].id)
        #expect(diff.unified.filter(\.startsChange).count == pairs.count)
        #expect(diff.split.filter { $0.line.kind == .insertion }.first?.line.new == 44)
    }

    @Test func comparingVersionsReconstructsBothSides() throws {
        for (old, new) in [("a", ""), ("", "one\ntwo"), ("a", "a\n"), ("a\nb\nc\nd", "a\n2\n3\nd"),
                           ("a\nb\na", "b\na\nb"), ("👋🏾a", "👋🏾b"), ("-old\nabc\n+new", "zzz\n--- stuff\n+++ more")] {
            let patch = try ReviewPatch.compare(old, new)
            let lines = LineDiff(file: patch.files[0]).unified.map(\.line)
            #expect(Data(lines.filter { $0.old != nil }.compactMap { $0.exactSource?.bytes }.joined()) == Data(old.utf8))
            #expect(Data(lines.filter { $0.new != nil }.compactMap { $0.exactSource?.bytes }.joined()) == Data(new.utf8))
        }
        #expect(throws: ReviewIssue.self) { try ReviewPatch.compare("abc", "abc") }
    }

    @Test func nativeComparisonDisclosesExactMixedTerminatorsAndUnicode() throws {
        let before = "same\r\nunchanged\nCafe\u{301}\rfinal"
        let after = "same\nunchanged\nCaf\u{e9}\r\nfinal\n"
        let patch = try ReviewPatch.compare(before, after)
        let all = LineDiff(file: patch.files[0]).unified.map(\.line)
        let changed = all.filter(\.changed)
        #expect(changed.filter { $0.kind == .deletion }.count == 3)
        #expect(changed.filter { $0.kind == .insertion }.count == 3)
        #expect(Data(all.filter { $0.old != nil }.compactMap { $0.exactSource?.bytes }.joined()) == Data(before.utf8))
        #expect(Data(all.filter { $0.new != nil }.compactMap { $0.exactSource?.bytes }.joined()) == Data(after.utf8))
        #expect(changed.contains { $0.text == "same" && $0.byteDetail == "CRLF" })
        #expect(changed.contains { $0.text == "same" && $0.byteDetail == "LF" })
        #expect(changed.contains { $0.byteDetail?.contains("65 CC 81") == true })
        #expect(changed.contains { $0.byteDetail?.contains("C3 A9") == true })
        #expect(changed.contains { $0.byteDetail == "No final newline" })
        #expect(patch.text.contains("Exact source byte annotations"))
        // These two strings are equal under Swift's canonical Unicode
        // equality, but have different bytes and must be reviewed.
        let canonical = try ReviewPatch.compare("e\u{301}", "\u{e9}")
        #expect(canonical.files[0].additions == 1 && canonical.files[0].deletions == 1)
    }

    @Test @MainActor func notesFollowFileSelectionAndClearWithReview() throws {
        let review = CodeReview()
        review.source = .pasted
        review.paste = Self.sample + "\n" + Self.sample.replacingOccurrences(of: "App.swift", with: "Private.swift")
        review.load()
        let files = try #require(review.patch?.files)
        for file in files {
            let line = try #require(LineDiff(file: file).unified.first { $0.line.kind == .insertion }?.line)
            review.saveNote("Check \(file.path)", on: line)
        }
        review.chooseFile(0)
        #expect(review.noteContext.contains("new line 43"))
        #expect(!review.noteContext.contains("Private"))
        review.chooseFile(nil)
        #expect(review.noteContext.contains("Private"))
        review.toggleViewed(0)
        review.reset()
        #expect(review.viewed.isEmpty && review.notes.isEmpty)
    }

    @Test @MainActor func githubReviewUsesOnlyTheActiveConnection() async throws {
        let content: [String: Any] = ["structuredContent": ["diff": ["diff": Self.sample]]]
        #expect(try PluginMCP.diffText(content) == Self.sample)
        #expect(try PluginMCP.diffText(["content": [["type": "text", "text": Self.sample]]]) == Self.sample)
        #expect(throws: ReviewIssue.self) { try PluginMCP.diffText(["isError": true]) }
        let library = PluginLibrary(connector: { $0 }, pullReader: { account, pr in
            #expect(account.plugin == .github && account.method == .token)
            if pr.number == 2 { try? await Task.sleep(nanoseconds: 300_000_000) }
            return Self.sample
        })
        let pr = try #require(GitHubPullRequest("owner/repo#1"))
        await #expect(throws: ReviewIssue.self) { try await library.githubDiff(pr) }
        var input = PluginAccount(.github)
        input.method = .token
        try await library.connect(input, remember: false)
        let review = CodeReview()
        review.open(pr, using: library)
        for _ in 0..<200 where review.loading { try await Task.sleep(nanoseconds: 1_000_000) }
        #expect(review.title == "owner/repo#1" && review.patch?.text == Self.sample)
        review.open(try #require(GitHubPullRequest("owner/repo#2")), using: library)
        await Task.yield()
        try await library.disconnect(.github)
        for _ in 0..<200 where review.loading { try await Task.sleep(nanoseconds: 1_000_000) }
        #expect(review.patch == nil && review.issue != nil)
    }

    @Test func longComparisonsKeepDistantChangesAndNotesInContext() throws {
        let old = (0..<4_000).map { "let item\($0) = \($0)" }
        var new = old
        new[3_994] = "let item3994 = -1"
        new.insert("// Intro", at: 2)
        let patch = try ReviewPatch.compare(old.joined(separator: "\n"), new.joined(separator: "\n"))
        #expect(patch.files[0].additions == 2 && patch.files[0].deletions == 1)
        let rows = LineDiff(file: patch.files[0]).unified
        #expect(rows.compactMap { $0.line.new == nil ? nil : $0.line.text } == new)
        let short = DiffRow.folding(rows, expanded: [], notes: [])
        #expect(short.count < 30)
        let gap = try #require(short.first { $0.folded > 0 })
        #expect(DiffRow.folding(rows, expanded: [gap.id], notes: []).count == rows.count)
        let pin = try #require(rows.first { $0.line.old == 2_000 })
        let noted = DiffRow.folding(rows, expanded: [], notes: [pin.id])
        #expect(noted.contains { $0.id == pin.id && $0.folded == 0 })
    }

    @Test func githubSearchAcceptsNestedAndAPIReferencesWithoutPromotingIssues() throws {
        let result = try PluginResults.github(["items": [
            ["number": 8, "url": "https://api.github.com/repos/acme/app/issues/8",
             "pull_request": ["url": "https://api.github.com/repos/acme/app/pulls/8"]],
            ["number": 9, "url": "https://api.github.com/repos/acme/app/pulls/9"],
            ["number": 10, "html_url": "https://github.com/acme/app/issues/10"],
            ["number": 11, "url": "https://api.github.com.example.com/repos/acme/app/pulls/11"]
        ]])
        let references = result.items.compactMap { $0.link.flatMap { GitHubPullRequest($0.absoluteString) } }
        #expect(references.map(\.label) == ["acme/app#8", "acme/app#9"])
        #expect(result.items[2].link?.path == "/acme/app/issues/10" && result.items[3].link == nil)
    }
}
