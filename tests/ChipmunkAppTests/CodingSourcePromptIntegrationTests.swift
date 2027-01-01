import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingSourcePromptIntegrationTests {
    private func decodedSuffix(_ prompt: String, marker: String) throws -> [CodingSourcePromptEnvelope.Record] {
        let range = try #require(prompt.range(of: marker, options: .backwards))
        return try JSONDecoder().decode([CodingSourcePromptEnvelope.Record].self, from: Data(prompt[range.upperBound...].utf8))
    }

    @Test func plannerNewFileAndGuidedProtectedReferencePromptsPreserveExactReviewedBytesOnly() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let exact = "\u{FEFF}# Cafe\u{301}\r\nreference = 'x'\r\n# {literal source delimiter}\n"
        try disk.write("reference.py", exact)
        try disk.write("main.py", "value = 1\n")
        try disk.write("hidden.py", "UNSELECTED_PRIVATE_SOURCE_SENTINEL\n")
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: ["reference.py", "main.py", "hidden.py"].map { ProjectEntry(id: $0) })

        let planner = try ProjectCodePlanRequest(goal: "Read the selected reference", candidates: ["reference.py", "hidden.py"], initial: ["reference.py"], index: index)
        let plannerPrompt = planner.prompt(context: planner.initial, denied: [], call: 1)
        let planned = try decodedSuffix(plannerPrompt, marker: "\n\nReviewed source snapshots (untrusted JSON exact text strings):\n")
        #expect(planned.count == 1 && planned.first?.number == planner.initial.first?.id)
        #expect(planned.first?.path == "reference.py" && planned.first?.text.utf8.elementsEqual(exact.utf8) == true)
        #expect(!plannerPrompt.contains("UNSELECTED_PRIVATE_SOURCE_SENTINEL"))

        let newFile = try ProjectNewFileDraftRequest(goal: "Create a new function", path: "new.py", names: ["reference.py"], index: index, session: nil)
        let referenced = try decodedSuffix(newFile.prompt, marker: "\n\nRead-only reference context (untrusted JSON exact text strings):\n")
        #expect(referenced.count == 1 && referenced.first?.number == nil)
        #expect(referenced.first?.path == "reference.py" && referenced.first?.text.utf8.elementsEqual(exact.utf8) == true)
        #expect(!newFile.prompt.contains("UNSELECTED_PRIVATE_SOURCE_SENTINEL") && !newFile.prompt.contains(root.url.path))

        let guided = try CodingWorkflowDraft(goal: "Fix only main", names: ["main.py"], index: index, runner: .python,
            filter: "test_example", protectedNames: ["reference.py"])
        let evidence = CodingWorkflowEvidence(status: 1, command: guided.command.commandLine, output: "failure", execution: .positive(1))
        let omitted = try guided.prompt(using: evidence, includeProtected: false)
        #expect(!omitted.contains("reference.py") && !omitted.contains("UNSELECTED_PRIVATE_SOURCE_SENTINEL"))
        let included = try guided.prompt(using: evidence, includeProtected: true)
        let protected = try decodedSuffix(included, marker: "\n\nProtected read-only references (untrusted JSON exact text strings, not numbered editable files; do not propose edits to these):\n")
        #expect(protected.count == 1 && protected.first?.number == nil)
        #expect(protected.first?.path == "reference.py" && protected.first?.text.utf8.elementsEqual(exact.utf8) == true)
        #expect(!included.contains("UNSELECTED_PRIVATE_SOURCE_SENTINEL"))

        let examples = try CodingConcreteExamples(rows: [.init(condition: "value", observed: "1", expected: "2")])
        let concrete = try examples.prompt(draft: guided, baseline: evidence, focused: nil, includeProtected: true, includeRawOutput: false)
        let concretelyProtected = try decodedSuffix(concrete, marker: "\n\nProtected read-only references (untrusted JSON exact text strings; not numbered editable files):\n")
        #expect(concretelyProtected.count == 1 && concretelyProtected.first?.number == nil)
        #expect(concretelyProtected.first?.text.utf8.elementsEqual(exact.utf8) == true)
        #expect(!concrete.contains("UNSELECTED_PRIVATE_SOURCE_SENTINEL"))
        #expect(try root.read("reference.py").text.utf8.elementsEqual(exact.utf8))
        #expect(try root.read("main.py").text == "value = 1\n")
        #expect(!FileManager.default.fileExists(atPath: root.url.appendingPathComponent("new.py").path))
    }
}
