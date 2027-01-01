import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ReviewedFileQuestionTests {
    private func prepare(_ f: ScratchProject, _ model: ChatViewModel,
                         names: Set<String>) async throws -> ReviewedFileQuestion {
        model.coding.open(f.url)
        for _ in 0..<600 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index)
        return try await ReviewedFileQuestion.prepare(question: "Summarize the selected source.", names: names, index: index,
            session: model.current?.id, endpoint: try #require(model.endpoint), model: model.selectedModel, effort: model.selectedEffort, clientID: try #require(model.reviewedLocalClientID))
    }

    @Test func actualOneProviderCallIncludesEveryReviewedFileWithoutUnselectedNamesOrText() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture()
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("Relevant.md", "Check edge cases")
        try f.write("Second.md", "Synthetic context")
        try f.write("Private-plan.md", "private-plan")
        let model = fixture.model
        model.selectedModel = try #require(model.models.first).name
        let review = try await prepare(f, model, names: ["Relevant.md", "Second.md"])
        #expect(review.current(model: model))
        #expect(review.request.prompt.contains("Relevant.md") && review.request.prompt.contains("Second.md"))
        #expect(!review.request.prompt.contains("Private-plan.md") && !review.request.prompt.contains("private-plan"))
        let before = model.usage.snapshot().day.requests
        let authorization = try #require(CodingModelConsent(reviewed: review.request).consume(review.request))
        var output = "", validations = 0
        let started = model.runWorkspaceTask(for: .code) { client in
            do {
                output = try await authorization.stream(client: client) {
                    try await review.validateSources()
                    guard review.current(model: model) else { throw ProjectProblem("Changed route") }
                    validations += 1
                }
                await #expect(throws: ProjectProblem.self) { _ = try await authorization.stream(client: client) {} }
            } catch { Issue.record(error) }
        }
        #expect(started)
        try await fixture.finish()
        #expect(validations == 2 && output.contains("received-focus") && !output.contains("saw-private"))
        #expect(model.usage.snapshot().day.requests == before + 1)
        #expect(model.projectActions.pending == nil)
        #expect(try review.index.root.read("Relevant.md").text == "Check edge cases")
    }

    @Test func newlyIgnoredSourceAndDifferentModelInvalidateBeforeDispatch() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture()
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("draft.md", "Check edge cases")
        _ = try await f.git(["init", "--quiet"])
        let model = fixture.model
        model.selectedModel = try #require(model.models.first).name
        let review = try await prepare(f, model, names: ["draft.md"])
        model.selectedModel = try #require(model.models.last).name
        #expect(!review.current(model: model))
        model.selectedModel = review.request.model
        #expect(review.current(model: model))
        try f.write(".gitignore", "draft.md\n")
        let before = model.usage.snapshot().day.requests
        let authorization = try #require(CodingModelConsent(reviewed: review.request).consume(review.request))
        let started = model.runWorkspaceTask(for: .code) { client in
            await #expect(throws: ProjectProblem.self) {
                _ = try await authorization.stream(client: client) { try await review.validateSources() }
            }
        }
        #expect(started)
        try await fixture.finish()
        #expect(model.usage.snapshot().day.requests == before)
        await #expect(throws: ProjectProblem.self) {
            _ = try await ReviewedFileQuestion.prepare(question: "?", names: ["draft.md"], index: review.index,
                session: review.session, endpoint: review.request.endpoint, model: review.request.model, effort: review.effort, clientID: review.request.clientID)
        }
    }

    @Test func sourceChangesAfterActualSingleCallDiscardUnvalidatedAnswer() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture()
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("draft.md", "Check edge cases")
        let model = fixture.model
        model.selectedModel = try #require(model.models.first).name
        let review = try await prepare(f, model, names: ["draft.md"])
        let before = model.usage.snapshot().day.requests
        let authorization = try #require(CodingModelConsent(reviewed: review.request).consume(review.request))
        var checks = 0, result: String?
        let started = model.runWorkspaceTask(for: .code) { client in
            do {
                result = try await authorization.stream(client: client) {
                    checks += 1
                    if checks == 2 { try f.write("draft.md", "changed externally") }
                    try await review.validateSources()
                }
            } catch { #expect(error is ProjectProblem) }
        }
        #expect(started)
        try await fixture.finish()
        #expect(checks == 2 && result == nil)
        #expect(model.usage.snapshot().day.requests == before + 1)
        #expect(try review.index.root.read("draft.md").text == "changed externally")
    }
}
