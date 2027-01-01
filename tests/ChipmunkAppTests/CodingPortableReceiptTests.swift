import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingPortableReceiptTests {
    @Test func receiptDoesNotLeakAnyProjectTextOrClaimQualityTests() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        try disk.write("PrivateCustomerName.swift", "let SecretSource = 7\n")
        try disk.write("PrivateCustomerTest.swift", "// protected source secret\n")
        try disk.write("Package.swift", "// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"Demo\")")
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "PrivateCustomerName.swift"), ProjectEntry(id: "PrivateCustomerTest.swift"), ProjectEntry(id: "Package.swift")])
        let draft = try CodingWorkflowDraft(goal: "Private goal with token SecretXYZ", names: ["PrivateCustomerName.swift"], index: index,
            runner: .swift, filter: "PrivateNamedFilter", additionalChecks: [.init(runner: .swiftBuild, filter: "")],
            protectedNames: ["PrivateCustomerTest.swift"])
        var report = CodingWorkflowReport(draft: draft)
        let baseline = CodingWorkflowEvidence(status: 1, command: draft.command.commandLine, output: "SECRET_ERROR", execution: .positive(2))
        report.recordBaseline(baseline)
        report.recordEditAttempt(["PrivateCustomerName.swift"]); report.recordApplied()
        report.recordVerification(.init(status: 0, command: draft.command.commandLine, output: "SECRET_LOG", execution: .positive(3)), reason: "")
        report.recordAdditional(index: 0, result: .init(evidence: .init(status: 0, command: draft.suite.additional[0].command.commandLine,
            output: "PRIVATE_COMMAND_RESULT", execution: .buildOnly), reason: "SECRET_REASON"))
        let receipt = CodingPortableReceipt(report: report)
        let json = try receipt.json()
        #expect(CodingPortableReceipt.read(json) == receipt)
        #expect(CodingPortableReceipt.read(json.replacingOccurrences(of: "\n", with: "\r\n")) == receipt)
        for forbidden in ["PrivateCustomerName", "PrivateCustomerTest", "PrivateNamedFilter", "Private goal", "SecretXYZ", "SecretSource",
                          "SECRET_ERROR", "SECRET_LOG", "PRIVATE_COMMAND_RESULT", "SECRET_REASON", report.id.uuidString, disk.url.path,
                          draft.command.commandLine, draft.suite.additional[0].command.commandLine] {
            #expect(!json.contains(forbidden))
        }
        #expect(receipt.historical && !receipt.attested && receipt.editableFileCount == 1 && receipt.protectedFileCount == 1)
        let round = try #require(receipt.rounds.first)
        #expect(round.input?.actualExit == 1 && round.input?.observedCount == 2 && round.input?.confirmed == false)
        #expect(round.primary.observation == .testsObserved && round.primary.observedCount == 3 && round.primary.confirmed)
        #expect(round.additional.first?.purpose == .buildOnly && round.additional.first?.observation == .buildOnly)
        #expect(round.additional.first?.observedCount == nil && round.additional.first?.confirmed == true)
        #expect(round.suiteConfirmed)
        let parsed = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(parsed["schemaVersion"] as? Int == 1)
        #expect(parsed["kind"] as? String == "chipmunk.workflow.receipt")
    }

    @Test func receiptRefusesWrongKindOrMismatchedCommand() {
        let spec = CodingVerificationSpec(runner: .swiftBuild, filter: "")
        let wrong = CodingWorkflowEvidence(status: 0, command: "reviewed", output: "", execution: .positive(10))
        let check = CodingPortableReceipt.Check(spec: spec, command: "reviewed", evidence: wrong, attempted: true)
        #expect(check.observation == .receiptUnconfirmed && check.actualExit == nil && check.observedCount == nil && !check.confirmed)
        let different = CodingWorkflowEvidence(status: 0, command: "unreviewed", output: "", execution: .buildOnly)
        let mismatch = CodingPortableReceipt.Check(spec: spec, command: "reviewed", evidence: different, attempted: true)
        #expect(mismatch.observation == .receiptUnconfirmed && !mismatch.confirmed)
        let missing = CodingPortableReceipt.Check(spec: spec, command: "reviewed", evidence: nil, attempted: false)
        #expect(missing.observation == .notRun && !missing.confirmed)
        let failure = CodingWorkflowEvidence(status: 1, command: "reviewed", output: "", execution: .buildOnly)
        let unsuccessful = CodingPortableReceipt.Check(spec: spec, command: "reviewed", evidence: failure, attempted: true)
        #expect(unsuccessful.actualExit == 1 && unsuccessful.observation == .buildOnly && !unsuccessful.confirmed)
    }
}
