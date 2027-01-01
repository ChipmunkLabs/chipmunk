import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentNavigationTests {
    @Test func exactSourceAndOpenOnlyTestRequestInvalidateOnScopeOrByteChanges() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("src.swift", "line one\nline two\n")
        try f.write("tests.swift", "func testExample() {}\n")
        let model = fixture.model, work = model.coding
        await model.newSession()
        work.open(f.url)
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index), source = try index.root.read("src.swift")
        let target = ProjectSubagentSourceTarget(root: index.root, snapshot: index.snapshot,
                                                 session: model.current?.id, path: source.id, line: 2,
                                                 version: CodingSourceVersion(source))
        let before = model.usage.snapshot().day.requests
        let sourceRequest = try ProjectSubagentNavigationRequest.source(target, model: model)
        let testRequest = try ProjectSubagentNavigationRequest.tests(model: model)
        if case .discoverTests(let request) = testRequest.action { #expect(request.action == .discoverTests) }
        else { Issue.record("Expected open-only Test Navigator setup") }
        try sourceRequest.validate(model: model)
        try testRequest.validate(model: model)
        #expect(try target.validate(index: index, session: model.current?.id).id == source.id)
        #expect(model.projectActions.pending == nil && !model.isGenerating)
        let wrongLine = ProjectSubagentSourceTarget(root: index.root, snapshot: index.snapshot,
            session: model.current?.id, path: source.id, line: 99, version: CodingSourceVersion(source))
        #expect(throws: ProjectProblem.self) { _ = try ProjectSubagentNavigationRequest.source(wrongLine, model: model) }
        let wrongPath = ProjectSubagentSourceTarget(root: index.root, snapshot: index.snapshot,
            session: model.current?.id, path: "tests.swift", line: 1, version: CodingSourceVersion(source))
        #expect(throws: ProjectProblem.self) { _ = try ProjectSubagentNavigationRequest.source(wrongPath, model: model) }
        try f.write(source.id, "line one changed\nline two\n")
        #expect(throws: ProjectProblem.self) { try sourceRequest.validate(model: model) }
        work.refresh()
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(throws: ProjectProblem.self) { try testRequest.validate(model: model) }
        let afterRefresh = try ProjectSubagentNavigationRequest.tests(model: model)
        model.selectedModel = "changed-model"
        #expect(throws: ProjectProblem.self) { try afterRefresh.validate(model: model) }
        #expect(model.usage.snapshot().day.requests == before && model.projectActions.pending == nil)
    }
}
