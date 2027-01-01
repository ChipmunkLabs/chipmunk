import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectQuestionTests {
    @Test func toolsCanOnlyUseTheReviewedFiles() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("Module.swift", "let a = 1")
        try f.write("Library.swift", "let b = 2")
        try f.write("Other.swift", "not approved")
        let index = try await ProjectIndex.load(ProjectFolderScope(f.url))
        let task = try ProjectQuestion(question: "Where is b?", names: ["Module.swift", "Library.swift"], index: index)
        #expect(!task.manifest.contains("Other"))
        #expect(try task.resolve("[2,1]").map(\.id) == task.files.map(\.id).reversed())
        for input in ["[3]", "[0]", "[-1]", "[]", "[2,2]", "1", "[\"Other.swift\"]", "[1] run"] {
            #expect(throws: ProjectProblem.self) { _ = try task.resolve(input) }
        }
        try f.write("Library.swift", "let b = 3")
        #expect(throws: ProjectProblem.self) { _ = try task.resolve("[1,2]") }
        #expect(throws: ProjectProblem.self) { _ = try ProjectQuestion(question: "?", names: ["../out"], index: index) }
    }

    @Test func aSingleReadExcludesUnchosenTextAndChecksScope() async throws {
        let f = ScratchProject()
        let local = await WorkspaceModelFixture()
        defer { f.cleanup(); local.cleanup() }
        try f.write("Relevant.md", "Check edge cases")
        try f.write("Secret.md", "private-plan")
        try f.write("Large.md", String(repeating: "z", count: 50000))
        let index = try await ProjectIndex.load(ProjectFolderScope(f.url))
        #expect(throws: ProjectProblem.self) { _ = try ProjectQuestion(question: "?", names: ["Large.md"], index: index) }
        let task = try ProjectQuestion(question: "Summarize", names: ["Relevant.md"], index: index)
        var response = "", selected = [String]()
        #expect(local.model.runWorkspaceTask(for: .code) { client in
            do {
                response = try await task.answer(client: client, model: "first", stillCurrent: { true }, using: { selected = $0.map(\.id) }) { _ in }
                await #expect(throws: CancellationError.self) {
                    _ = try await task.answer(client: client, model: "first", stillCurrent: { false }, using: { _ in
                        Issue.record("Late request")
                    }) { _ in }
                }
            } catch { Issue.record(error) }
        })
        try await local.finish()
        #expect(selected == ["Relevant.md"])
        #expect(response.contains("received-focus"))
        #expect(!response.contains("saw-private"))
    }
}
