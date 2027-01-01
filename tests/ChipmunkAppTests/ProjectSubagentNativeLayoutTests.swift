import AppKit
import SwiftUI
import Testing
import ChipmunkCore
@testable import ChipmunkApp

/// Native offscreen captures using exclusively disposable projects and a
/// synthetic transport fixture. No other window, account or user file is
/// displayed or captured. Run only with the explicit render flag.
@Suite(.serialized)
struct ProjectSubagentNativeLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_AGENT_RENDER"] == "1"))
    func captureRolePresetsCandidateDiffRepeatAssessmentAndMiniRetry() async throws {
        let fixture = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { fixture.cleanup(); workspace.cleanup() }
        try fixture.write("Arithmetic.swift", "func doubled(_ value: Int) -> Int {\n    return value + value + 1\n}\n")
        try fixture.write("Tests.swift", "// Owner-reviewed boundary tests remain unchanged\n")
        try fixture.write("NewContext.swift", "// Additional indexed context; never read by the proposal sheet\n")
        let model = workspace.model
        model.coding.open(fixture.url)
        for _ in 0..<100 where model.coding.index == nil { try await Task.sleep(for: .milliseconds(10)) }
        let index = try #require(model.coding.index)
        let scope = ProjectSubagentScope(root: index.root, endpoint: try #require(model.endpoint))
        let output = ProcessInfo.processInfo.environment["CHIPMUNK_AGENT_RENDER_DIR"].map { URL(fileURLWithPath: $0) } ??
            FileManager.default.temporaryDirectory.appendingPathComponent("chipmunk-agent-render-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let roles: [ProjectSubagentRole?] = [.investigator, .tester, nil]
        let setup: [ProjectSubagentWorkerSetup] = [
            .init(role: .investigator, modelID: "first", focus: "Trace the incorrect return value and identify its exact source location."),
            .init(role: .tester, modelID: "second", focus: "Check the zero and negative input cases."),
            .init(role: nil, modelID: "second", focus: "Summarize independent evidence and missing checks.")
        ]
        try await captureThemes("role-settings", size: NSSize(width: 620, height: 560), output: output) {
            ProjectSubagentWorkerEditor(roles: roles, available: model.models.map(\.name), defaultModel: model.selectedModel,
                                        existing: setup) { _ in }
        }

        let presetDraft = ProjectSubagentPresetDraft(workerSetups: setup, execution: .serial, format: .sourceLocated)
        _ = try model.subagentHistory.saveRolePreset(name: "Boundary review team", scope: scope, settings: presetDraft)
        try await captureThemes("role-presets", size: NSSize(width: 680, height: 580), output: output) {
            ProjectSubagentPresetView(history: model.subagentHistory, scope: scope, currentSettings: presetDraft,
                                      stillCurrent: { true }) { _ in }
        }

        try await captureThemes("agent-setup", size: NSSize(width: 700, height: 570), output: output) {
            ProjectSubagentsView(model: model, history: model.subagentHistory, index: index,
                                names: ["Arithmetic.swift", "Tests.swift"])
        }

        let request = try ProjectQuestion(question: "Correct the return value. Keep the function signature.",
                                          names: ["Arithmetic.swift", "Tests.swift"], index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.investigator, .tester], synthesizes: false, format: .patchCandidates)
        let review = ProjectSubagentReview(plan: plan, modelName: model.selectedModel, history: model.subagentHistory, scope: scope)
        var calls = 0
        await review.run(stillCurrent: { true }, send: { _, _, receive in
            calls += 1
            let response = calls == 1 ?
                #"[{"number":1,"old":"return value + value + 1","new":"return value + value"}]"# :
                #"[{"number":1,"old":"return value + value + 1","new":"return value * 2"}]"#
            receive(response); return response
        })
        let baseline = try model.subagentHistory.currentReportForEvidence(review.id, in: scope)
        #expect(baseline.completedCount == 2)
        let candidateContext = try ProjectSubagentCandidateContext(record: baseline, scope: scope, index: index)
        try await captureThemes("candidate-diff", size: NSSize(width: 850, height: 640), output: output) {
            ProjectSubagentCandidateCompareView(context: candidateContext, model: model, history: model.subagentHistory) {}
        }
        try await captureThemes("candidate-comparison", size: NSSize(width: 850, height: 640), output: output) {
            ProjectSubagentCandidateCompareView(context: candidateContext, model: model, history: model.subagentHistory,
                                                initialCandidateID: candidateContext.candidates[0].id,
                                                initialComparisonID: candidateContext.candidates[1].id) {}
        }
        #expect(try index.root.read("Arithmetic.swift").sameVersion(as: request.files[0]))

        try fixture.write("Arithmetic.swift", "func doubled(_ value: Int) -> Int {\n    return value + value + 2\n}\n")
        let nextIndex = ProjectIndex(root: index.root, entries: index.entries)
        let repeatPlan = try ProjectSubagentPlan(repeating: baseline, currentScope: scope, modelName: model.selectedModel, index: nextIndex)
        let repeated = ProjectSubagentReview(plan: repeatPlan, modelName: model.selectedModel, history: model.subagentHistory, scope: scope)
        let freshReply = #"[{"number":1,"old":"return value + value + 2","new":"return value + value"}]"#
        await repeated.run(stillCurrent: { true }, send: { _, _, receive in receive(freshReply); return freshReply })
        let latest = try model.subagentHistory.currentReportForEvidence(repeated.id, in: scope)
        let comparison = try ProjectSubagentRepeatComparison(baseline: baseline, current: latest)
        try await captureThemes("repeat-baseline", size: NSSize(width: 850, height: 620), output: output) {
            ProjectSubagentRepeatComparisonView(comparison: comparison)
        }

        model.coding.refresh()
        for _ in 0..<100 where model.coding.index?.snapshot == index.snapshot { try await Task.sleep(for: .milliseconds(10)) }
        let assessmentIndex = try #require(model.coding.index)
        let findingRequest = try ProjectQuestion(question: "Inspect remaining incorrect result",
                                                 names: ["Arithmetic.swift", "Tests.swift"], index: assessmentIndex)
        let findingPlan = try ProjectSubagentPlan(request: findingRequest, workers: [.reviewer, .tester], synthesizes: false,
                                                   format: .sourceLocated)
        let findingsReview = ProjectSubagentReview(plan: findingPlan, modelName: model.selectedModel,
                                                   history: model.subagentHistory, scope: scope)
        let findingReply = #"{"summary":"review","findings":[{"file":1,"quote":"return value + value + 2","priority":"blocker","title":"Incorrect doubled result","detail":"The extra constant changes the expected output for every small integer input.","check":"Run a zero-input and negative-input regression test."}],"additionalEvidence":[{"path":"NewContext.swift","reason":"Inspect the upstream requirement before choosing a candidate."},{"path":"../private.txt","reason":"Unsupported guessed path; must not be selected."}]}"#
        await findingsReview.run(stillCurrent: { true }, send: { _, _, receive in receive(findingReply); return findingReply })
        let findingRecord = try model.subagentHistory.currentReportForEvidence(findingsReview.id, in: scope)
        let assessment = try ProjectSubagentAssessmentContext(record: findingRecord, currentScope: scope, index: assessmentIndex)
        let finding = try #require(assessment.findings.first)
        try model.subagentHistory.saveFindingAssessment(finding.key, in: scope, judgment: .needsCheck,
                                                       note: "Confirm expected integer behavior with the owner’s named checks.")
        try await captureThemes("finding-assessment", size: NSSize(width: 820, height: 620), output: output) {
            ProjectSubagentAssessmentView(context: assessment, history: model.subagentHistory, model: model,
                                           inspectTests: {}, openSource: { _ in }, closeParent: {})
        }

        let focused = try ProjectSubagentFocusedRepairContext(recordID: findingRecord.id, history: model.subagentHistory,
                                                              index: assessmentIndex, scope: scope)
        try await captureThemes("focused-repair", size: NSSize(width: 860, height: 660), output: output) {
            ProjectSubagentFocusedRepairView(context: focused, history: model.subagentHistory, model: model, openGuided: { _ in },
                                            openCandidates: { _ in }, candidateReplacesSetup: false)
        }

        let expanded = try ProjectSubagentExpandedSetup(from: findingRecord, currentScope: scope, index: assessmentIndex)
        try await captureThemes("additional-evidence", size: NSSize(width: 730, height: 650), output: output) {
            ProjectSubagentExpandedEvidenceView(setup: expanded, replaceCurrent: false, stillCurrent: { true }) { _ in }
        }
        #expect(expanded.names == ["Arithmetic.swift", "Tests.swift"])
        #expect(expanded.suggestions.contains(where: { $0.request.path == "NewContext.swift" && $0.availability == .selectable }))

        let team = model.miniChips
        team.draft = "@Scout break-stream"
        try team.send(using: model)
        try await workspace.finish()
        #expect(team.assignments.last?.turns.first?.state == .failed)
        let retry = try team.prepareRetry(using: model)
        try await captureThemes("mini-retry", size: NSSize(width: 700, height: 620), output: output) {
            MiniRetryReviewView(approval: retry) { _ in }
        }
        #expect(team.assignments.last?.attempt == 1)
        print("AGENT_LAYOUT_OUTPUT \(output.path)")
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_AGENT_RENDER"] == "1"))
    func captureQualificationSelectionReviewAndHistoricalReceiptWithoutRunningChecks() async throws {
        let fixture = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { fixture.cleanup(); workspace.cleanup() }
        try fixture.write("calc.py", "def doubled(value):\n    return value + value + 1\n")
        try fixture.write("test_calc.py", """
        import unittest
        from calc import doubled
        class ArithmeticTest(unittest.TestCase):
            def test_doubled(self):
                self.assertEqual(doubled(2), 4)
        """)
        try fixture.write("notes.txt", "Synthetic independent fixture context")
        let model = workspace.model
        model.coding.open(fixture.url)
        for _ in 0..<100 where model.coding.index == nil { try await Task.sleep(for: .milliseconds(10)) }
        let index = try #require(model.coding.index)
        let scope = ProjectSubagentScope(root: index.root, endpoint: try #require(model.endpoint))
        let request = try ProjectQuestion(question: "Synthetic reviewed arithmetic candidate", names: ["calc.py", "test_calc.py"], index: index)
        let authority = try ProjectSubagentSourceAuthority(index: index, names: ["calc.py", "test_calc.py"])
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false,
                                         format: .patchCandidates, sourceAuthority: authority)
        let review = ProjectSubagentReview(plan: plan, modelName: "Synthetic layout", history: model.subagentHistory, scope: scope)
        let reply = #"[{"number":1,"old":"return value + value + 1","new":"return value + value"}]"#
        await review.run(stillCurrent: { true }, send: { _, _, _ in reply })
        let record = try model.subagentHistory.currentReportForEvidence(review.id, in: scope)
        let context = try ProjectSubagentCandidateContext(record: record, scope: scope, index: index)
        let candidate = try #require(context.candidates.first)
        let session = model.current?.id
        let output = ProcessInfo.processInfo.environment["CHIPMUNK_AGENT_RENDER_DIR"].map { URL(fileURLWithPath: $0) } ??
            FileManager.default.temporaryDirectory.appendingPathComponent("chipmunk-qualification-render-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try await captureThemes("qualification-setup", size: NSSize(width: 920, height: 710), output: output) {
            ProjectSubagentQualificationView(context: context, candidateID: candidate.id, model: model, history: model.subagentHistory, session: session)
        }
        let preview = try await ProjectSubagentQualificationFixture(context: context, candidateID: candidate.id,
            selected: ["calc.py", "test_calc.py", "notes.txt"], index: index, scope: scope, session: session)
        try await captureThemes("qualification-review", size: NSSize(width: 920, height: 710), output: output) {
            ProjectSubagentQualificationView(context: context, candidateID: candidate.id, model: model, history: model.subagentHistory,
                                             session: session, initialFixture: preview)
        }
        let named = try #require(preview.tests.first(where: { $0.name == "test_doubled" }))
        let fakeStatus = IsolatedPythonStatus(version: IsolatedPythonLimits.version, runtime: IsolatedPythonLimits.runtimeVersion,
            runtimeDigest: String(repeating: "a", count: 64), ready: true, issue: nil)
        let execution = try #require(ProjectSubagentQualificationExecution(status: fakeStatus))
        let reviewed = try await preview.plan(test: named, suite: "ArithmeticTest", execution: execution,
            ownerReviewedFiles: preview.names, ownerReviewedDiffs: preview.changedPaths, executionAccepted: true, index: index)
        var receipt = try ProjectSubagentQualificationReceipt(plan: reviewed)
        _ = try receipt.claim(.baseline)
        receipt.stop("Synthetic static layout: interrupted claim; no process or test was run.", interrupted: true)
        #expect(receipt.valid && receipt.runs.isEmpty && model.subagentHistory.qualifications.isEmpty)
        try await captureThemes("qualification-receipt", size: NSSize(width: 720, height: 540), output: output) {
            ProjectSubagentQualificationReceiptView(receipt: receipt, title: "Saved private fixture qualification",
                detail: "Synthetic historical interrupted receipt · no current test proof", close: {})
        }
        try await captureThemes("qualification-receipt-narrow", size: NSSize(width: 610, height: 500), output: output) {
            ProjectSubagentQualificationReceiptView(receipt: receipt, title: "Saved private fixture qualification",
                detail: "Synthetic interrupted history · no actual process", close: {}, width: 610, height: 500)
        }
        #expect(try index.root.read("calc.py").sameVersion(as: request.files[0]))
        print("QUALIFICATION_LAYOUT_OUTPUT " + output.path)
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_AGENT_RENDER"] == "1"))
    func captureIndependentCandidateMatrixSetupReviewAndInterruptedReceiptWithoutRunningChecks() async throws {
        let fixture = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { fixture.cleanup(); workspace.cleanup() }
        try fixture.write("calc.py", "def doubled(value):\n    return value + value + 1\n")
        try fixture.write("test_calc.py", """
        import unittest
        from calc import doubled
        class ArithmeticTest(unittest.TestCase):
            def test_doubled(self):
                self.assertEqual(doubled(2), 4)
        """)
        let model = workspace.model
        model.coding.open(fixture.url)
        for _ in 0..<100 where model.coding.index == nil { try await Task.sleep(for: .milliseconds(10)) }
        let index = try #require(model.coding.index)
        let scope = ProjectSubagentScope(root: index.root, endpoint: try #require(model.endpoint))
        let request = try ProjectQuestion(question: "Synthetic independent arithmetic alternatives", names: ["calc.py", "test_calc.py"], index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false, format: .patchCandidates)
        let review = ProjectSubagentReview(plan: plan, modelName: "Synthetic matrix layout", history: model.subagentHistory, scope: scope)
        var calls = 0
        await review.run(stillCurrent: { true }, send: { _, _, _ in
            calls += 1
            return calls == 1 ? #"[{"number":1,"old":"return value + value + 1","new":"return value + value"}]"# :
                #"[{"number":1,"old":"return value + value + 1","new":"return value + value + 2"}]"#
        })
        let record = try model.subagentHistory.currentReportForEvidence(review.id, in: scope)
        let context = try ProjectSubagentCandidateContext(record: record, scope: scope, index: index)
        #expect(context.candidates.count == 2)
        let session = model.current?.id
        let output = ProcessInfo.processInfo.environment["CHIPMUNK_AGENT_RENDER_DIR"].map { URL(fileURLWithPath: $0) } ??
            FileManager.default.temporaryDirectory.appendingPathComponent("chipmunk-matrix-render-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try await captureThemes("matrix-setup", size: NSSize(width: 920, height: 720), output: output) {
            ProjectSubagentQualificationMatrixView(context: context, model: model, history: model.subagentHistory, session: session)
        }
        var previews: [ProjectSubagentQualificationFixture] = []
        var plans: [ProjectSubagentQualificationPlan] = []
        let fakeStatus = IsolatedPythonStatus(version: IsolatedPythonLimits.version, runtime: IsolatedPythonLimits.runtimeVersion,
            runtimeDigest: String(repeating: "d", count: 64), ready: true, issue: nil)
        let execution = try #require(ProjectSubagentQualificationExecution(status: fakeStatus))
        for candidate in context.candidates {
            let fixture = try await ProjectSubagentQualificationFixture(context: context, candidateID: candidate.id,
                selected: ["calc.py", "test_calc.py"], index: index, scope: scope, session: session)
            previews.append(fixture)
            let test = try #require(fixture.tests.first)
            plans.append(try await fixture.plan(test: test, suite: "ArithmeticTest", execution: execution,
                ownerReviewedFiles: fixture.names, ownerReviewedDiffs: fixture.changedPaths, executionAccepted: true, index: index))
        }
        try await captureThemes("matrix-review", size: NSSize(width: 920, height: 720), output: output) {
            ProjectSubagentQualificationMatrixView(context: context, model: model, history: model.subagentHistory,
                session: session, initialFixtures: previews)
        }
        let matrix = try ProjectSubagentQualificationMatrixPlan(plans)
        var receipt = try ProjectSubagentQualificationMatrixReceipt(plan: matrix)
        _ = try receipt.claimNext()
        receipt.stop("Synthetic static layout: interrupted baseline claim; no process was run.", interrupted: true)
        #expect(receipt.valid && receipt.runs.isEmpty && model.subagentHistory.matrices.isEmpty)
        try await captureThemes("matrix-receipt", size: NSSize(width: 760, height: 620), output: output) {
            ProjectSubagentQualificationMatrixReceiptView(receipt: receipt, titleFor: { id in
                context.candidates.first(where: { $0.id == id })?.title ?? id.uuidString
            }, close: {})
        }
        #expect(try index.root.read("calc.py").sameVersion(as: request.files[0]))
        print("MATRIX_LAYOUT_OUTPUT " + output.path)
    }

    @MainActor
    private func captureThemes<Content: View>(_ name: String, size: NSSize, output: URL,
                                               @ViewBuilder view: () -> Content) async throws {
        for (label, appearance, scheme) in [("dark", NSAppearance.Name.darkAqua, ColorScheme.dark), ("light", .aqua, .light)] {
            // A bare hosted sheet does not inherit the real window's
            // opaque material. Supply a representative opaque native sheet
            // background to avoid falsely invisible light-theme text when
            // inspecting the captured PNG over transparent black.
            var native = NSColor.windowBackgroundColor
            NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
                native = NSColor.windowBackgroundColor.usingColorSpace(.deviceRGB) ?? NSColor.windowBackgroundColor
            }
            let background = Color(nsColor: native)
            try await capture(view().frame(width: size.width, height: size.height).background(background)
                .environment(\.colorScheme, scheme), size: size, appearance: appearance,
                              to: output.appendingPathComponent("agent-\(name)-\(label).png"))
        }
    }

    @MainActor
    private func capture<Content: View>(_ content: Content, size: NSSize, appearance: NSAppearance.Name,
                                       to url: URL) async throws {
        _ = NSApplication.shared
        let rect = NSRect(x: -12000, y: -12000, width: size.width, height: size.height)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: content.frame(width: size.width, height: size.height))
        host.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); Self.retainedWindows.append(window) }
        try await Task.sleep(for: .milliseconds(350))
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(bitmap.pixelsWide >= Int(size.width) && bitmap.pixelsHigh >= Int(size.height))
        #expect(png.count > 5_000)
        try png.write(to: url)
        print("AGENT_RENDER \(url.lastPathComponent) \(bitmap.pixelsWide)x\(bitmap.pixelsHigh) \(png.count) bytes")
    }
}
