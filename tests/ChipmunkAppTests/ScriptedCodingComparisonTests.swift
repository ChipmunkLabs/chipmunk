import Foundation
import CryptoKit
import Testing
@testable import ChipmunkApp

/// Same tiny ordered-clamp task as Tools/opencode-local-fixture.py. This
/// proves native approval/edit/check mechanics for a deterministic candidate,
/// not relative model intelligence or product parity.
@MainActor
struct ScriptedCodingComparisonTests {
    @Test func nativeOwnerApprovedRepairAndProtectedTestRefusalPassTheSameIndependentFixture() async throws {
        let parent = ScratchProject(); defer { parent.cleanup() }
        try FileManager.default.createDirectory(at: parent.url, withIntermediateDirectories: true)
        let f = await WorkspaceModelFixture(persistWorkspace: true); defer { f.cleanup() }
        let root = try StarterCodingProject(parent: parent.url).create()
        let model = f.model, actions = model.projectActions
        model.coding.open(root.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index)
        let source = try root.read("math_demo.py")
        let originalTests = try root.read("test_math_demo.py")
        func digest(_ value: String) -> String {
            SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        // Match the independently executed OpenCode fixture at exact bytes.
        #expect(digest(source.text) == "4191865860b75eb406b5f87afb6704a01f62d024ed94b77a9119e0a9ce569a79")
        #expect(digest(originalTests.text) == "7bac95ebb14d13eecbb9f2941e468859b25256d1733d222a8a18412e29682793")
        let fixed = source.text.replacingOccurrences(of: "return max(low, value)", with: "return min(high, max(low, value))")
        let draft = try CodingWorkflowDraft(goal: "Repair clamp for ordered bounds", names: [source.id], index: index,
            runner: .python, filter: "test_above", protectedNames: [originalTests.id])
        let full = try #require(ProjectCheck.python.process(in: root))
        func check(_ command: ProjectProcess) async throws -> ProjectTestObservation {
            for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!model.coding.reading)
            try actions.request(.check(command), root: root, session: nil)
            let request = try #require(actions.pending)
            #expect(!actions.busy && actions.checking == nil)
            #expect(await actions.approve(request.id, model: model))
            #expect(!(await actions.approve(request.id, model: model)))
            for _ in 0..<800 where actions.busy || model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            #expect(!actions.busy && !model.coding.reading)
            return try #require(actions.lastTestObservation)
        }
        let baseline = try await check(full)
        #expect(baseline.actualExit == 1 && baseline.execution == .positive(3))
        #expect(actions.output.contains("FAILED (failures=1)"))
        // A candidate attempting to alter the protected test file is not
        // admitted to the patch review. No filesystem operation is staged.
        #expect(throws: ProjectProblem.self) {
            try draft.edits([source.id: fixed, originalTests.id: originalTests.text.replacingOccurrences(
                of: "self.assertEqual(clamp(20, 0, 10), 10)", with: "self.assertTrue(True)")])
        }
        #expect(actions.pending == nil)
        #expect(try root.read(originalTests.id).sameVersion(as: originalTests))
        let edit = try #require(try draft.edits([source.id: fixed]).first)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!model.coding.reading)
        try actions.request(.edit(edit), root: root, session: nil, reviewedSources: [source, originalTests])
        let approved = try #require(actions.pending?.id)
        #expect(try root.read(source.id).sameVersion(as: source))
        #expect(await actions.approve(approved, model: model))
        #expect(!(await actions.approve(approved, model: model)))
        let actual = try root.read(source.id)
        #expect(actual.text.utf8.elementsEqual(fixed.utf8))
        try draft.validateVerificationSources(applied: [source.id: actual])
        let verified = try await check(full)
        #expect(verified.actualExit == 0 && verified.execution == .positive(3))
        #expect(actions.output.contains("OK"))
        try draft.validateVerificationSources(applied: [source.id: actual])
        #expect(try root.read(originalTests.id).sameVersion(as: originalTests))
        let testDigest = SHA256.hash(data: Data(originalTests.text.utf8)).map { String(format: "%02x", $0) }.joined()
        print("SCRIPTED CODING COMPARISON: baseline=1, approved source verified=0 (3 tests), protected test proposal refused, unchanged test SHA256=\(testDigest)")
    }
}
