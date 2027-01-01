import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

private actor EligibilityDispatchCounter {
    var count = 0
    func begin() -> UUID { count += 1; return UUID() }
    func read() -> Int { count }
}

private final class EligibilityNoTransportProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)) }
    override func stopLoading() {}
}

@MainActor
struct CodingGuidedEligibilityTests {
    @Test func newlyIgnoredUnchangedSourceCannotBeReviewedOrDisclosedFromStaleGitIndex() async throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        try disk.write("main.py", "value = 1\n")
        try disk.write("test_values.py", "import unittest\n")
        _ = try await disk.git(["init", "-q"])
        let root = try ProjectFolderScope(disk.url), index = try await ProjectIndex.load(root)
        try #require(index.entries.contains(where: { $0.id == "main.py" && $0.gitEligibility == .untracked }))
        let draft = try await CodingWorkflowDraft.prepare(goal: "Change value", names: ["main.py"], index: index,
            runner: .python, filter: "test_value", additionalChecks: [], protectedNames: [], primaryDeclaration: nil, mode: .repair)
        let before = try root.read("main.py")
        let baseline = CodingWorkflowEvidence(status: 1, command: draft.command.commandLine, output: "synthetic prior check", execution: .positive(1))
        let endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/v1"))
        let prompt = try draft.prompt(using: baseline, includeProtected: false)
        let counter = EligibilityDispatchCounter(), config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [EligibilityNoTransportProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let hooks = ModelUsageHooks(begin: { _,_ in await counter.begin() }, finish: { _,_,_,_ in })
        let client = OMLXClient(endpoint: endpoint, session: session, usage: hooks)
        let reviewed = CodingPreparedModelRequest(prompt: prompt, instructions: CodingSuggestionFormat.targeted.instructions,
            endpoint: endpoint, model: "fixture", rootIdentity: root.identity, session: nil, snapshot: draft.selection.source, clientID: client.reviewedClientID)
        let authorized = try #require(CodingModelConsent(reviewed: reviewed).consume(reviewed))
        try disk.write(".gitignore", "main.py\n")
        #expect(try root.read("main.py").sameVersion(as: before))
        await #expect(throws: ProjectProblem.self) { try await draft.validateEligibility() }
        await #expect(throws: ProjectProblem.self) {
            try await CodingWorkflowDraft.prepare(goal: "Change", names: ["main.py"], index: index, runner: .python, filter: "test_value",
                additionalChecks: [], protectedNames: [], primaryDeclaration: nil, mode: .repair)
        }
        await #expect(throws: ProjectProblem.self) {
            _ = try await authorized.stream(client: client) { try await draft.validateEligibility(); try draft.validateSources() }
        }
        #expect(await counter.read() == 0)
        #expect(try root.read("main.py").sameVersion(as: before))
    }

    @Test func finalCentralAuthorizationRejectsEditableSourceDriftDuringAsyncCheckPreflight() async throws {
        let disk = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); workspace.cleanup() }
        try disk.write("main.py", "value = 1\n")
        try disk.write("test_target.py", "import unittest\nclass Target(unittest.TestCase):\n    def test_target(self):\n        print('UNEXPECTED_DISPATCH_MARKER')\n")
        let model = workspace.model, actions = model.projectActions
        model.coding.open(disk.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(for: .milliseconds(10)) }
        let index = try #require(model.coding.index), root = index.root
        let draft = try await CodingWorkflowDraft.prepare(goal: "Verify exact reviewed source", names: ["main.py"], index: index,
            runner: .python, filter: "test_target", additionalChecks: [], protectedNames: [], primaryDeclaration: nil, mode: .verifyOnly)
        try actions.request(.check(draft.command), root: root, session: model.current?.id)
        let pending = try #require(actions.pending)
        var callbacks = 0
        let accepted = await actions.approve(pending.id, model: model, stillAuthorized: {
            callbacks += 1
            do {
                if callbacks == 2 { try disk.write("main.py", "value = 9\n") }
                try draft.validateVerificationSources(applied: [:])
                return true
            } catch { return false }
        })
        #expect(callbacks == 2 && !accepted && actions.pending == nil && actions.checking == nil)
        #expect(!actions.events.contains(where: { $0.requestID == pending.id && $0.label == "Started" }))
        #expect(!actions.output.contains("UNEXPECTED_DISPATCH_MARKER"))
        #expect(try root.read("main.py").text == "value = 9\n")
    }

    @Test func trackedSourceRemainsEligibleDespiteIgnoreButTrackingStatusDriftAndBlockedIndexFailClosed() async throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        try disk.write("main.py", "value = 1\n")
        _ = try await disk.git(["init", "-q"])
        _ = try await disk.git(["add", "main.py"])
        let root = try ProjectFolderScope(disk.url), index = try await ProjectIndex.load(root)
        let draft = try await CodingWorkflowDraft.prepare(goal: "Review tracked file", names: ["main.py"], index: index,
            runner: .python, filter: "test_value", additionalChecks: [], protectedNames: [], primaryDeclaration: nil, mode: .verifyOnly)
        try disk.write(".gitignore", "main.py\n")
        try await draft.validateEligibility()
        _ = try await disk.git(["rm", "--cached", "main.py"])
        await #expect(throws: ProjectProblem.self) { try await draft.validateEligibility() }
        var blocked = index; blocked.sourceScopeBlocked = true
        await #expect(throws: ProjectProblem.self) {
            try await CodingWorkflowDraft.prepare(goal: "Blocked", names: ["main.py"], index: blocked, runner: .python, filter: "test_value",
                additionalChecks: [], protectedNames: [], primaryDeclaration: nil, mode: .verifyOnly)
        }
    }
}
