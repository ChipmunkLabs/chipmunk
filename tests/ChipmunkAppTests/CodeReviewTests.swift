import Foundation
import Testing
@testable import ChipmunkApp
import ChipmunkCore

private let changes = """
    diff --git a/Recipe.swift b/Recipe.swift
    index 1122334..5588667 100644
    --- a/Recipe.swift
    +++ b/Recipe.swift
    @@ -1 +1,2 @@
    -let old = 0
    +let new = 1
    +++increment
    diff --git a/Unused file b/Unused file
    deleted file mode 100644
    --- a/Unused file
    +++ /dev/null
    @@ -1 +0,0 @@
    -private-plan
    """

struct CodeReviewTests {
    @Test func referencesOnlyProduceReadOnlyGitHubRequests() throws {
        for value in ["https://github.com/acme-co/app.v2/pull/36", "acme-co/app.v2#36",
                      " https://github.com/acme-co/app.v2/pull/36/files?view=split#diff-a "] {
            let pr = try #require(GitHubPullRequest(value))
            #expect(pr.label == "acme-co/app.v2#36")
            #expect(pr.apiPath == "/repos/acme-co/app.v2/pulls/36")
            #expect(!GitHubPullRequest.permittedCLI(["api", "--hostname", "github.com", "--method", "GET",
                                     "repos/acme-co/app.v2/pulls/36", "-H", "Accept: application/vnd.github.diff"]))
        }
        for invalid in ["http://github.com/o/r/pull/1", "https://github.com.example.org/o/r/pull/1",
                        "https://evil@github.com/o/r/pull/1", "https://github.com:443/o/r/pull/1",
                        "https://github.com/o/%2e%2e/pull/1", "https://github.com/o/r/pull/1/extra",
                        "https://github.com/o/r/issues/2", "a/..#1", "--host/r#1", "a/b#-1",
                        "o/r#0", "o/r#42 --input", "a/b#1\nanything", "a/b#1#2", "a/b/c#1"] {
            #expect(GitHubPullRequest(invalid) == nil, "\(invalid)")
        }
    }

    @Test func unifiedAndGitChangesAreSeparatedWithoutOpeningAnyPaths() throws {
        let patch = try ReviewPatch(changes)
        #expect(patch.files.map(\.path) == ["Recipe.swift", "Unused file"])
        #expect(patch.files.map(\.additions) == [2, 0])
        #expect(patch.files.map(\.deletions) == [1, 1])
        #expect(!patch.files[0].text.contains("private-plan"))
        #expect(patch.text == changes)
        let plain = "--- old.txt\r\n+++ new.txt\r\n@@ -1 +1 @@\r\n-old\r\n+new"
        #expect(try ReviewPatch(plain).files[0].path == "new.txt")
        let rename = "diff --git a/code b/code2\nsimilarity index 100%\nrename from code\nrename to code2"
        #expect(try ReviewPatch(rename).files.first?.path == "code2")
        for invalid in ["", "random text", "diff --git a/a b/a\n", "<html>Failed</html>",
                        String(repeating: "x", count: ReviewPatch.maxBytes + 1)] {
            #expect(throws: ReviewIssue.self) { try ReviewPatch(invalid) }
        }
    }

    @Test @MainActor func loadingDoesNotSendAnythingAndReviewUsesOnlySelectedFile() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        model.draftPrompt = "regular-task"
        let review = model.codeReview
        review.link = "https://github.com/example/recipes/pull/41"
        review.load { pr in
            #expect(pr.label == "example/recipes#41")
            return changes
        }
        for _ in 0..<200 where review.loading { try await Task.sleep(nanoseconds: 1_000_000) }
        #expect(review.title == "example/recipes#41")
        #expect(!model.isGenerating && review.feedback.isEmpty)
        review.chooseFile(0)
        review.modelID = "second"
        review.focus = "Check edge cases"
        review.review(using: model)
        #expect(review.reviewing && !model.canSendToChip && !model.canReset)
        review.chooseFile(1)
        review.review(using: model)
        try await fixture.finish()
        #expect(review.selectedFile?.id == 0)
        #expect(review.feedback == "second has-diff received-focus")
        #expect(model.sessions.isEmpty && model.draftPrompt == "regular-task" && model.selectedModel == "first")
        review.chooseFile(nil)
        #expect(review.feedback.isEmpty && review.tab == .changes)
        review.review(using: model)
        try await fixture.finish()
        #expect(review.feedback.contains("saw-private"))
        review.chooseFile(0)
        #expect(review.feedback == "second has-diff received-focus")
        #expect(review.hasReview(for: 0) && review.hasReview(for: nil) && !review.hasReview(for: 1))
        try await model.fullReset()
        #expect(!review.hasReview(for: 0) && !review.hasReview(for: nil))
        #expect(review.patch == nil && review.feedback.isEmpty && review.link.isEmpty && review.focus.isEmpty)
    }

    @Test @MainActor func staleLoadsCannotReplaceNewInputAndOversizeReviewsAreRefused() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        let review = model.codeReview
        review.link = "invalid"
        review.load { _ in Issue.record("Invalid PR should not be fetched"); return "" }
        #expect(review.issue != nil)
        review.link = "owner/repo#7"
        review.load { _ in
            try? await Task.sleep(nanoseconds: 80_000_000)
            return changes
        }
        await Task.yield()
        review.reset()
        review.source = .pasted
        review.paste = changes + String(repeating: "x", count: ReviewPatch.reviewLimit)
        review.load()
        #expect(review.exceedsLimit)
        review.review(using: model)
        #expect(!model.isGenerating)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(review.title == "Pasted diff" && review.exceedsLimit)
        review.chooseFile(0)
        review.review(using: model)
        model.stopWorkspaceTask(for: .review)
        try await fixture.finish()
        #expect(review.issue == "Stopped" && !review.reviewing)
        #expect(review.paste.hasPrefix(changes))
    }

    @Test func posixReaderNeverWaitsForDescendantPipeOrCancelledChildAndUsesExplicitEnvironment() async throws {
        // The shell is a fixed disposable test fixture only. The production
        // GitHub route launches its configured absolute CLI directly.
        func process(_ executable: String, _ args: [String]) -> Process {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: executable)
            task.arguments = args
            return task
        }
        let held = ContinuousClock.now
        await #expect(throws: ReviewIssue.self) {
            try await GitHubPullRequest.read(process("/bin/sh", ["-c", "/bin/sleep 30 & exit 0"]), timeout: 3_000_000_000)
        }
        #expect(held.duration(to: .now) < .seconds(2))
        let started = ContinuousClock.now
        let child = Task { try await GitHubPullRequest.read(process("/bin/sleep", ["30"])) }
        try await Task.sleep(for: .milliseconds(50))
        child.cancel()
        await #expect(throws: CancellationError.self) { try await child.value }
        #expect(started.duration(to: .now) < .seconds(2))
        await #expect(throws: ReviewIssue.self) {
            try await GitHubPullRequest.read(process("/usr/bin/false", []))
        }
        let env = process("/usr/bin/env", [])
        env.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        env.environment = ["CHIPMUNK_FIXTURE": "synthetic"]
        #expect(try await GitHubPullRequest.read(env) == "CHIPMUNK_FIXTURE=synthetic\n")
    }

    @Test func subprocessOutputIsLimitedAndTimeoutStopsTheReader() async throws {
        func process(_ executable: String, _ args: [String]) -> Process {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = args
            return process
        }
        let result = try await GitHubPullRequest.read(process("/bin/echo", ["hello"]))
        #expect(result == "hello\n")
        await #expect(throws: ReviewIssue.self) {
            try await GitHubPullRequest.read(process("/bin/sleep", ["4"]), timeout: 50_000_000)
        }
        await #expect(throws: ReviewIssue.self) {
            try await GitHubPullRequest.read(process("/usr/bin/head", ["-c", "1048577", "/dev/zero"]))
        }
    }
}
