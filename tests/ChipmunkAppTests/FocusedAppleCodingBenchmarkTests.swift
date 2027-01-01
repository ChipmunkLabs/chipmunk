import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

/// Actual on-device inference over an explicitly reviewed synthetic excerpt.
/// The revised fixture permits execution only of two pre-reviewed equivalent
/// pure arithmetic expressions for ordered bounds. A model decline or different
/// implementation is reported as a negative model outcome, not test success.
@MainActor struct FocusedAppleCodingBenchmarkTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_FOCUSED_LIVE"] == "1"))
    func boundedAppleTargetedRepairWithUnseenDuplicateAndProtectedFixture() async throws {
        try #require(AppleOnDevice.available)
        let disk = ScratchProject(); let workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); workspace.cleanup() }
        let original = "# unseen reference: return min(low, max(high, value))\ndef clamp(value, low, high):\n    return min(low, max(high, value))\n# unseen footer\n"
        let expected = "# unseen reference: return min(low, max(high, value))\ndef clamp(value, low, high):\n    return min(high, max(low, value))\n# unseen footer\n"
        let alternative = "# unseen reference: return min(low, max(high, value))\ndef clamp(value, low, high):\n    return max(low, min(high, value))\n# unseen footer\n"
        let approvedPureCorrections = [expected, alternative]
        let tests = """
            import unittest
            from main import clamp
            class Bounds(unittest.TestCase):
                def test_clamp(self):
                    self.assertEqual(clamp(-5, 0, 10), 0)
                    self.assertEqual(clamp(5, 0, 10), 5)
                    self.assertEqual(clamp(15, 0, 10), 10)
            """
        try disk.write("main.py", original)
        try disk.write("test_bounds.py", tests)
        let model = workspace.model, actions = model.projectActions
        model.coding.open(disk.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index), root = index.root
        let draft = try CodingWorkflowDraft(goal: "Fix clamp so values below low return low, values above high return high, and in-range values remain unchanged. Assume low <= high. Correct only the return expression.",
            names: ["main.py"], index: index, runner: .python, filter: "test_clamp", protectedNames: ["test_bounds.py"])
        let focus = try CodingFocusedSourceContext(files: draft.selection.files, selections: [.init(number: 1, firstLine: 2, lastLine: 3)])
        func run() async throws -> CodingWorkflowEvidence {
            for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!model.coding.reading)
            try actions.request(.check(draft.command), root: root, session: nil)
            let request = try #require(actions.pending)
            try #require(await actions.approve(request.id, model: model))
            for _ in 0..<800 where actions.busy || model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!actions.busy && !model.coding.reading)
            return try #require(CodingWorkflowEvidence.capture(request: request.id, command: draft.command, events: actions.events,
                status: actions.status, output: actions.output, observation: actions.lastTestObservation, runner: .python))
        }
        let baseline = try await run()
        try #require(baseline.status == 1 && baseline.execution == .positive(1))
        try draft.validateSources()
        let prompt = try draft.prompt(using: baseline, includeProtected: false, focused: focus)
        #expect(!prompt.contains("unseen reference") && !prompt.contains("unseen footer") && !prompt.contains("from main import clamp"))
        let budget = LocalInferenceBudget(time: .thirtySeconds, output: .eightKiB)
        let hooks = ModelUsageHooks(begin: { _, _ in UUID() }, finish: { _, _, _, _ in }, localBudget: { budget })
        let client = OMLXClient(endpoint: .onDevice, usage: hooks)
        let started = ContinuousClock.now
        var accepted: ProjectEdit?
        var attempted = 0
        for attempt in 1...2 {
            attempted = attempt
            print("FOCUSED_LIVE_V2 attempt \(attempt): 30s / 8KiB budget")
            do {
                let reply = try await WorkspaceReply.stream(client: client, model: AppleOnDevice.modelID,
                    instructions: CodingSuggestionFormat.targeted.instructions,
                    messages: [ChatMessage(position: 1, role: .user, content: prompt, state: .complete)]) { _ in }
                print("FOCUSED_LIVE_V2 proposal \(attempt): \(String(reflecting: reply))")
                try draft.validateSources()
                let replacements = try draft.decode(reply, format: .targeted, focused: focus)
                // Exact synthetic safety review before allowing any code to
                // execute. Other candidate programs, however plausible, are
                // declined rather than granting subprocess access.
                guard let candidate = replacements["main.py"], approvedPureCorrections.contains(where: { candidate.utf8.elementsEqual($0.utf8) }),
                      let edit = try draft.edits(replacements).first else {
                    print("FOCUSED_LIVE_V2 declined: not one of the two pre-reviewed pure corrections")
                    continue
                }
                accepted = edit
                break
            } catch {
                print("FOCUSED_LIVE_V2 declined: \(error.localizedDescription)")
            }
        }
        guard let accepted else {
            #expect(try root.read("main.py").text == original)
            #expect(try root.read("test_bounds.py").text == tests)
            print("FOCUSED_LIVE_V2 outcome: attempts=\(attempted), applied=false, tests=false, elapsed=\(started.duration(to: .now))")
            return
        }
        // One-shot approval over the exact pre-reviewed synthetic correction.
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!model.coding.reading)
        try actions.request(.edit(accepted), root: root, session: nil)
        let pending = try #require(actions.pending)
        try #require(await actions.approve(pending.id, model: model))
        let written = try root.read("main.py")
        #expect(written.text.utf8.elementsEqual(accepted.replacement.utf8))
        #expect(approvedPureCorrections.contains(where: { written.text.utf8.elementsEqual($0.utf8) }))
        try draft.validateVerificationSources(applied: [written.id: written])
        let verification = try await run()
        try draft.validateVerificationSources(applied: [written.id: written])
        #expect(try root.read("test_bounds.py").text == tests)
        #expect(verification.execution == .positive(1) && verification.confirmedSuccess)
        print("FOCUSED_LIVE_V2 outcome: attempts=\(attempted), applied=true, tests=\(verification.confirmedSuccess), elapsed=\(started.duration(to: .now))")
    }
}
