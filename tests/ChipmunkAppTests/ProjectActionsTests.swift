import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectActionsTests {
    private func opened(_ project: ScratchProject, _ model: ChatViewModel) async throws -> ProjectFolderScope {
        model.coding.open(project.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        return try #require(model.coding.root)
    }

    @Test func previewDenyApproveOnceAndVerifyUndo() async throws {
        let f = ScratchProject()
        let local = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); local.cleanup() }
        try f.write("test.py", "print('old')\r\n")
        let m = local.model, tools = m.projectActions
        let root = try await opened(f, m)
        let before = try root.read("test.py")
        let edit = try ProjectEdit(file: before, replacement: "print('updated')\n")
        try tools.request(.edit(edit), root: root, session: nil)
        let declined = try #require(tools.pending?.id)
        tools.discard()
        await tools.approve(declined, model: m)
        #expect(try root.read("test.py").sameVersion(as: before))
        try tools.request(.edit(edit), root: root, session: nil)
        let accepted = try #require(tools.pending?.id)
        await tools.approve(declined, model: m)
        #expect(tools.pending?.id == accepted)
        await tools.approve(accepted, model: m)
        #expect(tools.issue == nil)
        #expect(try root.read("test.py").text == "print('updated')\r\n")
        await tools.approve(accepted, model: m)
        #expect(tools.events.filter { $0.label == "Applied" }.count == 1)
        // Applied edits trigger an async project refresh. Wait for the exact
        // refreshed index before staging its subsequent undo review.
        for _ in 0..<500 where m.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!m.coding.reading)
        let undo = try #require(tools.lastUndo)
        let reverse = try ProjectEdit(file: undo.file, replacement: undo.original)
        try tools.request(.edit(reverse), root: root, session: nil)
        let second = try #require(tools.pending?.id)
        await tools.approve(second, model: m)
        #expect(try root.read("test.py").text == before.text)
    }

    @Test func staleExpiredOrWrongChatNeverWrites() async throws {
        let f = ScratchProject()
        let local = await WorkspaceModelFixture()
        defer { f.cleanup(); local.cleanup() }
        try f.write("a.txt", "draft")
        let m = local.model, actions = m.projectActions
        let root = try await opened(f, m)
        let edit = try ProjectEdit(file: root.read("a.txt"), replacement: "edited")
        try actions.request(.edit(edit), root: root, session: "somewhere-else")
        let first = try #require(actions.pending?.id)
        await actions.approve(first, model: m)
        #expect(actions.pending == nil)
        try actions.request(.edit(edit), root: root, session: nil)
        let request = try #require(actions.pending)
        await actions.approve(request.id, model: m, now: request.expires)
        #expect(actions.issue?.contains("expired") == true)
        #expect(try root.read("a.txt").text == "draft")
        try actions.request(.edit(edit), root: root, session: nil)
        let last = try #require(actions.pending?.id)
        try f.write("a.txt", "user change")
        await actions.approve(last, model: m)
        #expect(actions.issue != nil)
        #expect(try root.read("a.txt").text == "user change")
        #expect(actions.lastUndo == nil)
    }

    @Test func proposedFixAndApprovedChecksExerciseRealExitCodes() async throws {
        let f = ScratchProject()
        let local = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); local.cleanup() }
        let source = "import unittest\nclass Example(unittest.TestCase):\n    def test_add(self): self.assertEqual(1+1, 3)\n"
        try f.write("test_fixture.py", source)
        let m = local.model, actions = m.projectActions
        let root = try await opened(f, m)
        guard let preset = ProjectCheck.python.process(in: root) else { Issue.record("Missing Python"); return }
        func check() async throws {
            try actions.request(.check(preset), root: root, session: nil)
            let request = try #require(actions.pending)
            #expect(actions.checking == nil)
            await actions.approve(request.id, model: m)
            for _ in 0..<800 where actions.busy || m.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            #expect(!actions.busy && !m.coding.reading)
        }
        try await check()
        #expect(actions.status.hasPrefix("Exit 1"))
        #expect(actions.output.contains("FAIL"))
        #expect(actions.outputRoot == root && actions.outputSession == m.current?.id)
        let edit = try ProjectEdit(file: root.read("test_fixture.py"), replacement: source.replacingOccurrences(of: ", 3", with: ", 2"))
        try actions.request(.edit(edit), root: root, session: nil)
        let id = try #require(actions.pending?.id)
        await actions.approve(id, model: m)
        for _ in 0..<500 where m.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!m.coding.reading)
        try await check()
        #expect(actions.status.hasPrefix("Exit 0"))
        #expect(actions.output.contains("OK"))
        #expect(actions.outputRoot == root && actions.outputSession == m.current?.id)
        let other = ProjectProcess(executable: "/usr/bin/true", arguments: [], directory: root.url)
        #expect(throws: (any Error).self) { try actions.request(.check(other), root: root, session: nil) }
        let log = ProjectActions(directory: local.directory.appendingPathComponent("workspace"))
        #expect(log.events.count == actions.events.count)
        #expect(!log.events.contains { $0.detail.contains("test_add") })
    }

    @Test func focusedChecksOnlyAllowOnePlainNameAndRunOnce() async throws {
        let f = ScratchProject()
        let local = await WorkspaceModelFixture()
        defer { f.cleanup(); local.cleanup() }
        try f.write("test_example.py", """
        import unittest
        class Example(unittest.TestCase):
            def test_small(self): self.assertTrue(True)
            def test_other(self): self.fail()
        """)
        let model = local.model, actions = model.projectActions
        let root = try await opened(f, model)
        for invalid in ["", "a/b", "-x", "a b", "foo|bar", "foo.*", "🔐", String(repeating: "a", count: 129)] {
            #expect(ProjectCheck.swift.process(in: root, filter: invalid) == nil)
        }
        for runner in ProjectCheck.allCases {
            if let usual = runner.process(in: root) {
                #expect(ProjectCheck.permits(usual, in: root))
                let extra = ProjectProcess(executable: usual.executable, arguments: usual.arguments + ["--", "test"], directory: root.url)
                #expect(!ProjectCheck.permits(extra, in: root))
                if runner.supportsFilter {
                    let target = try #require(runner.process(in: root, filter: "test_small"))
                    #expect(ProjectCheck.permits(target, in: root))
                } else { #expect(runner.process(in: root, filter: "test_small") == nil) }
            }
        }
        let process = try #require(ProjectCheck.python.process(in: root, filter: "test_small"))
        try actions.request(.check(process), root: root, session: nil)
        let request = try #require(actions.pending)
        #expect(!(await actions.approve(request.id, model: model, paired: true)))
        #expect(await actions.approve(request.id, model: model))
        #expect(!(await actions.approve(request.id, model: model)))
        for _ in 0..<800 where actions.busy { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(actions.status.hasPrefix("Exit 0"))
        #expect(actions.output.contains("Ran 1 test"))
    }

    @Test func checkLimitsAndCancellation() async throws {
        let dir = FileManager.default.temporaryDirectory
        let slow = ProjectProcess(executable: "/bin/sleep", arguments: ["4"], directory: dir, timeout: 0.1)
        await #expect(throws: ProjectProblem.self) { _ = try await slow.run() }
        let capped = ProjectProcess(executable: "/bin/echo", arguments: ["abcdef"], directory: dir, byteLimit: 3)
        await #expect(throws: ProjectProblem.self) { _ = try await capped.run() }
        let task = Task { try await slow.run() }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }
}
