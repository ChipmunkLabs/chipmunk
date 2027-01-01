import Testing
@testable import ChipmunkApp

@MainActor struct CodingGuidedLocalWorkTests {
    @Test func exactOriginalReplacementGateDoesNotTreatCanonicalOrNewlineEditsAsUnchanged() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let original = "# Cafe\u{301}\r\nvalue = 1\r\n"
        try disk.write("main.py", original)
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py")])
        let draft = try CodingWorkflowDraft(goal: "Fix value", names: ["main.py"], index: index, runner: .python, filter: "test_value")
        #expect(draft.originalReplacementsMatch(["main.py": original]))
        #expect(!draft.originalReplacementsMatch(["main.py": "# Café\r\nvalue = 1\r\n"]))
        #expect(!draft.originalReplacementsMatch(["main.py": "# Cafe\u{301}\nvalue = 1\n"]))
        #expect(!draft.originalReplacementsMatch(["main.py": original, "unreviewed.py": "extra"]))
        #expect(!draft.originalReplacementsMatch([:]))
        #expect(try root.read("main.py").text.utf8.elementsEqual(original.utf8))
    }
}
