import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectCandidateSingleApprovalTests {
    @Test func pendingCandidateEditRechecksAllReferencesAndProviderBeforeFinalApproval() async throws {
        let disk = ScratchProject(), fixture = await WorkspaceModelFixture()
        defer { disk.cleanup(); fixture.cleanup() }
        try disk.write("target.swift", "let total = 1")
        try disk.write("reference.txt", "Original requirement")
        let m = fixture.model
        m.coding.open(disk.url)
        for _ in 0..<100 where m.coding.index == nil { try await Task.sleep(for: .milliseconds(10)) }
        let root = try #require(m.coding.root)
        let route = try #require(m.endpoint)
        let actions = ProjectActions()
        let target = try root.read("target.swift")
        let reference = try root.read("reference.txt")
        let edit = try ProjectEdit(file: target, replacement: "let total = 2")
        try actions.request(.edit(edit), root: root, session: m.current?.id,
                            reviewedSources: [target, reference], requiredEndpoint: route)
        let first = try #require(actions.pending?.id)
        #expect(try root.read("target.swift").text == target.text)
        try disk.write("reference.txt", "Updated requirement")
        #expect(!(await actions.approve(first, model: m)))
        #expect(try root.read("target.swift").text == target.text)
        #expect(actions.pending == nil)
        #expect(actions.issue?.contains("reviewed source changed") == true)
        #expect(actions.events.allSatisfy { $0.label != "Started" && $0.label != "Applied" })

        let newReference = try root.read("reference.txt")
        try actions.request(.edit(edit), root: root, session: m.current?.id,
                            reviewedSources: [target, newReference], requiredEndpoint: route)
        let second = try #require(actions.pending?.id)
        await m.applyEndpoint(LocalAPIEndpoint("http://localhost:1235/v1"), session: fixture.session)
        #expect(!(await actions.approve(second, model: m, paired: true)))
        #expect(try root.read("target.swift").text == target.text)
        await m.applyEndpoint(route, session: fixture.session)
        try actions.request(.edit(edit), root: root, session: m.current?.id,
                            reviewedSources: [target, newReference], requiredEndpoint: route)
        let approved = try #require(actions.pending?.id)
        #expect(await actions.approve(approved, model: m))
        #expect(try root.read("target.swift").text == "let total = 2")
        #expect(try root.read("reference.txt").text == "Updated requirement")
        #expect(!(await actions.approve(approved, model: m)))
        #expect(actions.events.filter { $0.label == "Applied" }.count == 1)
    }
}
