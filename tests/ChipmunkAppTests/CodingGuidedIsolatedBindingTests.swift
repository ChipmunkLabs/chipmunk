import Foundation
import AppKit
import SwiftUI
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor struct CodingGuidedIsolatedBindingTests {
    private static var retainedWindows: [NSWindow] = []
    private func setup(_ disk: ScratchProject) async throws -> (ProjectIndex, CodingWorkflowRecoveryRecord, CodingGuidedIsolatedBinding) {
        try disk.write("main.py", "value = 5\n# PRIVATE_GUIDED_COPY_SOURCE\n")
        try disk.write("helper.txt", "OWNER_PROTECTED_REFERENCE\n")
        try disk.write("extra.txt", "Optional fixture dependency\n")
        try disk.write("test_values.py", """
            import unittest
            from main import value
            class Values(unittest.TestCase):
                def test_target(self):
                    self.assertEqual(value, 5)
            """)
        let index = try await ProjectIndex.load(ProjectFolderScope(disk.url))
        let catalog = try ProjectTestCatalog.load(index: index)
        let candidate = try #require(catalog.entries.first { $0.name == "test_target" })
        let selected = try catalog.selection(candidate, index: index)
        let declaration = try CodingGuidedDeclaration(selection: selected, catalog: catalog)
        let draft = try CodingWorkflowDraft(goal: "Verify selected behavior", names: ["main.py"], index: index, runner: .python,
            filter: "test_target", protectedNames: ["helper.txt"], primaryDeclaration: declaration, mode: .verifyOnly)
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_target", bindPrimaryChecks: true, bindEdits: false)
        return (index, record, try await CodingGuidedIsolatedBinding.prepare(record: record, index: index, sessionID: nil))
    }

    private func result(_ reviewed: IsolatedPythonPreparation.Reviewed, wrongRuntime: Bool = false, current: Bool = true) throws -> IsolatedPythonResultPresentation {
        let runtime = IsolatedPythonStatus(version: IsolatedPythonLimits.version, runtime: IsolatedPythonLimits.runtimeVersion,
            runtimeDigest: String(repeating: "a", count: 64), ready: true, issue: nil)
        let object: [String: Any] = ["id": reviewed.id.uuidString.lowercased(), "path": reviewed.request.selection.path,
            "suite": reviewed.request.selection.suite, "method": reviewed.request.selection.method, "sourceDigest": reviewed.request.sourceDigest ?? "",
            "testsRun": 1, "failures": 0, "errors": 0, "skipped": 0, "expectedFailures": 0, "unexpectedSuccesses": 0]
        let receipt = try JSONDecoder().decode(IsolatedPythonTestReceipt.self, from: JSONSerialization.data(withJSONObject: object))
        let observation = IsolatedPythonObservation(id: reviewed.id, runtime: runtime.runtime,
            runtimeDigest: wrongRuntime ? String(repeating: "b", count: 64) : runtime.runtimeDigest, outcome: .exited,
            exitCode: 0, output: "PRIVATE_GUIDED_COPY_OUTPUT", changedPaths: [], receipt: receipt, cleanupConfirmed: true, issue: nil)
        return .init(reviewed: reviewed, expectedStatus: runtime, observation: observation, currentSource: current, currentIssue: nil)
    }

    @Test func syntheticReceiptBindsEveryRequiredVersionAndNeverClaimsOrdinarySuite() async throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let (index, record, binding) = try await setup(disk)
        #expect(binding.requiredPaths == ["main.py","helper.txt","test_values.py"])
        let missing = try await binding.preparation.prepare(paths: ["test_values.py","main.py"], suite: "Values")
        await #expect(throws: ProjectProblem.self) { try await binding.validate(missing, index: index, sessionID: nil) }
        let full = try await binding.preparation.prepare(paths: binding.requiredPaths.union(["extra.txt"]), suite: "Values")
        try await binding.validate(full, index: index, sessionID: nil)
        let accepted = try await binding.receipt(for: result(full), record: record, index: index, sessionID: nil)
        #expect(accepted.valid && accepted.execution == .onePassed && accepted.currentSourceAtCapture)
        #expect(accepted.label == "One named unittest passed in isolated copy")
        #expect(accepted.copied.count == 4 && accepted.required.count == 3 && accepted.testReceipt?.testsRun == 1)
        let encoded = try JSONEncoder().encode(accepted), raw = String(decoding: encoded, as: UTF8.self)
        #expect(!raw.contains("PRIVATE_GUIDED_COPY_SOURCE") && !raw.contains("PRIVATE_GUIDED_COPY_OUTPUT") && !raw.contains("OWNER_PROTECTED_REFERENCE"))
        #expect(try JSONDecoder().decode(CodingGuidedIsolatedReceipt.self, from: encoded) == accepted)
        #expect(record.terminalKnown == false)
        let archive = ScratchProject(); defer { archive.cleanup() }
        var history: CodingWorkflowRecovery? = CodingWorkflowRecovery(directory: archive.url)
        try history!.begin(record)
        try history!.saveIsolatedReceiptAndClose(accepted, root: index.root)
        let saved = try #require(history!.records.first)
        #expect(saved.valid && saved.phase == .paused && saved.isolatedReceipt == accepted)
        #expect(saved.events == record.events && !saved.terminalKnown)
        #expect(throws: ProjectProblem.self) { try history!.saveIsolatedReceiptAndClose(accepted, root: index.root) }
        history = nil
        let reopened = CodingWorkflowRecovery(directory: archive.url)
        #expect(try reopened.currentReportForEvidence(record.id, in: index.root).isolatedReceipt == accepted)
        let mismatched = try await binding.receipt(for: result(full, wrongRuntime: true), record: record, index: index, sessionID: nil)
        #expect(mismatched.valid && mismatched.execution == .unconfirmed)
        // A historical copy result still has to describe the identical
        // approved worker payload, not just a request ID and copied names.
        let changedPayload = IsolatedPythonRequest(files: full.request.files.map { file in
            file.path == "main.py" ? .init(path: file.path, content: Data("value = 500\n".utf8)) : file
        }, selection: full.request.selection)
        let wrong = IsolatedPythonPreparation.Reviewed(request: changedPayload, snapshots: full.snapshots, root: full.root,
            indexID: full.indexID, session: full.session, requestDigest: try IsolatedPythonLimits.digest(IsolatedPythonLimits.encode(changedPayload)))
        await #expect(throws: ProjectProblem.self) { _ = try await binding.receipt(for: result(wrong, current: false), record: record, index: index, sessionID: nil) }
        // A matching historical copied result is not current verification if
        // an owner source changed after the actual preparation.
        try disk.write("main.py", "value = 99\n")
        let historical = try await binding.receipt(for: result(full), record: record, index: index, sessionID: nil)
        #expect(historical.execution == .onePassed && !historical.currentSourceAtCapture && historical.label.contains("Historical"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_HOUR_SPRINT_LAYOUT"] == "1"))
    func nativeSavedIsolatedReceiptRendersAsSeparateHistoricalResultInLightAndDark() async throws {
        _ = NSApplication.shared
        let disk = ScratchProject(), archive = ScratchProject()
        defer { disk.cleanup(); archive.cleanup() }
        let (index, record, binding) = try await setup(disk)
        let reviewed = try await binding.preparation.prepare(paths: binding.requiredPaths, suite: "Values")
        let receipt = try await binding.receipt(for: result(reviewed), record: record, index: index, sessionID: nil)
        let history = CodingWorkflowRecovery(directory: archive.url)
        try history.begin(record); try history.saveIsolatedReceiptAndClose(receipt, root: index.root)
        let original = try index.root.read("main.py")
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/hour-sprint-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let view = CodingWorkflowRecoveryView(history: history, index: index, initialSelection: record.id, load: { _ in Issue.record("Layout must not load a setup") })
                .environment(\.colorScheme, scheme).background(WorkspaceBackground())
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 830, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host; window.orderBack(nil)
            defer { window.orderOut(nil); Self.retainedWindows.append(window) }
            try await Task.sleep(for: .milliseconds(250)); host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            #expect(png.count > 10_000 && bitmap.pixelsWide >= 830 && bitmap.pixelsHigh >= 600)
            try png.write(to: output.appendingPathComponent("guided-isolated-receipt-\(scheme == .dark ? "dark" : "light").png"))
        }
        #expect(try index.root.read("main.py").sameVersion(as: original))
        #expect(history.records.first?.phase == .paused && history.records.first?.terminalKnown == false)
    }

}
