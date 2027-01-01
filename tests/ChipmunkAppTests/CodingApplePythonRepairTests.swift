import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct CodingApplePythonRepairTests {
    private func draft(_ disk: ScratchProject, source: String = "def cost(n):\n    return n - 1\n",
                       names: Set<String> = ["pricing.py"], mode: CodingWorkflowMode = .repair) throws -> CodingWorkflowDraft {
        for path in names { try disk.write(path, source) }
        try disk.write("test_price.py", "# PROTECTED_TEST_TEXT\n")
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: names.union(["test_price.py"]).map { ProjectEntry(id: $0) })
        return try CodingWorkflowDraft(goal: "Return double the count.", names: names, index: index,
            runner: .python, filter: "test_price", protectedNames: ["test_price.py"], mode: mode)
    }

    @Test func fullFileReplyRequiresOneReviewedPythonFileAndOneCompleteBlock() throws {
        let disk = ScratchProject()
        defer { disk.cleanup() }
        let reviewed = try draft(disk)
        let patch = "```python\ndef cost(n):\n    return n * 2\n```"
        let proposal = try CodingApplePythonRepair.decode(patch, draft: reviewed)
        #expect(proposal == ["pricing.py": "def cost(n):\n    return n * 2\n"])
        #expect(try reviewed.selection.root.read("pricing.py").text == reviewed.selection.files[0].text)
        for invalid in ["prose\n" + patch, patch + "\nextra", patch + "\n" + patch, String(patch.dropLast()),
                        "return 2", "```swift\nreturn 2\n```", "```python\n\n```", "```python\n\u{0}\n```",
                        "```python\nPRIVATE KEY-----\n```", "```python\n" + String(repeating: "x", count: 8192) + "\n```"] {
            #expect(throws: ProjectProblem.self) { try CodingApplePythonRepair.decode(invalid, draft: reviewed) }
        }
        try disk.write("test_price.py", "# changed while the model was running\n")
        #expect(throws: ProjectProblem.self) { try CodingApplePythonRepair.decode(patch, draft: reviewed) }
    }

    @Test func changesPreserveFileFramingAndRefuseNormalizedNoOps() throws {
        let disk = ScratchProject()
        defer { disk.cleanup() }
        let original = "\u{feff}def cost(n):\r\n    return n"
        let reviewed = try draft(disk, source: original)
        let same = "```py\ndef cost(n):\n    return n\n```"
        #expect(throws: ProjectProblem.self) { try CodingApplePythonRepair.decode(same, draft: reviewed) }
        let changes = try CodingApplePythonRepair.decode("```python\r\ndef cost(n):\n    return n * 2\r\n```", draft: reviewed)
        #expect(changes["pricing.py"]?.utf8.elementsEqual((original + " * 2").utf8) == true)
        try disk.write("pricing.py", "# new version\n")
        #expect(throws: ProjectProblem.self) { try CodingApplePythonRepair.decode(same, draft: reviewed) }
    }

    @Test func onlyAnUneditedFirstSuggestionCanBeDiscardedAndApprovalDoesNotCarryOver() throws {
        let disk = ScratchProject()
        defer { disk.cleanup() }
        let reviewed = try draft(disk)
        let evidence = CodingWorkflowEvidence(status: 1, command: reviewed.command.commandLine, output: "FAIL: test_price")
        let client = UUID()
        var review = CodingApplePythonRepair.Review()
        let suggestion = ["pricing.py": "def cost(n):\n    return n * 2  # café\n"]
        func request(_ round: Int = 0) throws -> CodingPreparedModelRequest {
            try CodingApplePythonRepair.request(draft: reviewed, evidence: evidence, includeProtected: false,
                session: nil, clientID: client, round: round, alternative: review.alternative)
        }
        let first = try request()
        #expect(!review.canDiscard(suggestion, draft: reviewed))
        review.record(suggestion, draft: reviewed)
        let edited = ["pricing.py": "def cost(n):\n    return n * 2  # cafe\u{301}\n"]
        #expect(!review.canDiscard(edited, draft: reviewed))
        #expect(throws: ProjectProblem.self) { try review.discard(edited, draft: reviewed) }
        let restored = try review.discard(suggestion, draft: reviewed)
        #expect(reviewed.originalReplacementsMatch(restored))
        #expect(try reviewed.selection.root.read("pricing.py").sameVersion(as: reviewed.selection.files[0]))
        let second = try request()
        #expect(!CodingModelConsent(reviewed: first).permits(second))
        #expect(!second.prompt.contains("café") && second.prompt.contains(reviewed.selection.files[0].text))
        #expect(throws: ProjectProblem.self) { try request(1) }
        review.record(suggestion, draft: reviewed)
        #expect(!review.canDiscard(suggestion, draft: reviewed))
    }

    @Test func discardingAProposalRechecksTheProtectedFile() throws {
        let disk = ScratchProject()
        defer { disk.cleanup() }
        let reviewed = try draft(disk)
        let proposal = ["pricing.py": "def cost(n):\n    return 0\n"]
        var review = CodingApplePythonRepair.Review()
        review.record(proposal, draft: reviewed)
        try disk.write("test_price.py", "# competing change\n")
        #expect(throws: ProjectProblem.self) { try review.discard(proposal, draft: reviewed) }
        #expect(!review.alternative)
    }

    @Test func malformedOutputCannotBeReusedOrOverwriteLocalChanges() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let reviewed = try draft(disk)
        let original = ["pricing.py": reviewed.selection.files[0].text]
        let failure = CodingWorkflowEvidence(status: 1, command: reviewed.command.commandLine, output: "FAIL: test_price")
        let client = UUID()
        var state = CodingApplePythonRepair.Review()
        func request() throws -> CodingPreparedModelRequest {
            try CodingApplePythonRepair.request(draft: reviewed, evidence: failure, includeProtected: false,
                session: nil, clientID: client, round: 0, alternative: state.alternative)
        }
        let consent = CodingModelConsent(reviewed: try request())
        #expect(throws: ProjectProblem.self) { try state.prepareAfterInvalidReply(["pricing.py": "# local edit"], draft: reviewed) }
        #expect(!state.alternative)
        try state.prepareAfterInvalidReply(original, draft: reviewed)
        #expect(state.alternative)
        #expect(try !consent.permits(request()))
        #expect(throws: ProjectProblem.self) { try state.prepareAfterInvalidReply(original, draft: reviewed) }
        var fresh = CodingApplePythonRepair.Review()
        try disk.write("test_price.py", "# outside change\n")
        #expect(throws: ProjectProblem.self) { try fresh.prepareAfterInvalidReply(original, draft: reviewed) }
        #expect(!fresh.alternative)
    }

    @Test func extraDirectionHasExactOneRequestConsentAndCannotCarryHiddenControlCharacters() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let reviewed = try draft(disk)
        let evidence = CodingWorkflowEvidence(status: 1, command: reviewed.command.commandLine, output: "FAIL: test_price")
        let client = UUID()
        func request(_ note: String) throws -> CodingPreparedModelRequest {
            try CodingApplePythonRepair.request(draft: reviewed, evidence: evidence, includeProtected: false,
                session: nil, clientID: client, round: 0, note: note)
        }
        let note = "Keep café in the comment.\nCheck zero."
        let exact = try request(note)
        let consent = CodingModelConsent(reviewed: exact)
        #expect(exact.prompt.hasSuffix(note))
        #expect(!exact.prompt.contains("PROTECTED_TEST_TEXT"))
        #expect(try !consent.permits(request("")))
        #expect(try !consent.permits(request(note.decomposedStringWithCanonicalMapping)))
        #expect(CodingApplePythonRepair.validNote(String(repeating: "é", count: 384)))
        #expect(throws: ProjectProblem.self) { try request(String(repeating: "é", count: 385)) }
        #expect(throws: ProjectProblem.self) { try request("test\u{202E}input") }
        #expect(throws: ProjectProblem.self) { try request("test\u{0}input") }
        #expect(consent.consume(exact) != nil)
        #expect(!consent.permits(exact))
    }

    @Test func retryAdviceDependsOnVisibleSignsAndActualLoopOperations() throws {
        let scalar = "def cost(x):\n    return x // 50\n"
        let failure = "self.assertEqual(cost(-12), -1)"
        #expect(try CodingApplePythonRepair.guidance(round: 0, source: scalar, alternative: true, failureLines: failure).contains("divmod"))
        #expect(try !CodingApplePythonRepair.guidance(round: 0, source: scalar, alternative: true).contains("divmod"))
        let collect = "for name in names:\n    if name not in output:\n        output.append(name)\n"
        #expect(try CodingApplePythonRepair.guidance(round: 1, source: collect).contains("membership"))
        let commented = collect.replacingOccurrences(of: "output.append", with: "# tracked values\n        output.append")
        #expect(try CodingApplePythonRepair.guidance(round: 1, source: commented).contains("membership"))
        #expect(try !CodingApplePythonRepair.guidance(round: 1, source: collect.replacingOccurrences(of: "output.append", with: "other.append")).contains("membership"))
        let total = "for n in numbers:\n    running += n\n"
        #expect(try CodingApplePythonRepair.guidance(round: 0, source: total, alternative: true).contains("running total"))
        #expect(try !CodingApplePythonRepair.guidance(round: 0, source: total.replacingOccurrences(of: "running", with: "# running"), alternative: true).contains("running total"))
    }

    @Test func changingAggregateHintRequiresTheSameCollectionInsideTheLoop() {
        let loop = "for job in queue:\n    if position < len(pending):\n"
        #expect(CodingApplePythonRepair.hasChangingLoopBound(loop + "        pending.pop()"))
        #expect(CodingApplePythonRepair.hasChangingLoopBound("while sum(stock) > 0:\n    stock[0] -= 1"))
        #expect(!CodingApplePythonRepair.hasChangingLoopBound(loop + "        finished.append(job)"))
        #expect(!CodingApplePythonRepair.hasChangingLoopBound(loop + "        pass\npending.clear()"))
        #expect(!CodingApplePythonRepair.hasChangingLoopBound(loop + "        pending[0] == job"))
        #expect(!CodingApplePythonRepair.hasChangingLoopBound("# if len(pending):\npending.pop()"))
    }

    @Test func repairGuidanceUsesCodeAndIgnoresLiteralsAndComments() throws {
        let plain = "def count(n):\n    return n - 1\n"
        let misleading = "def count(n):\n    \"\"\"\n    for item in collection:\n        n // 2\n    \"\"\"\n    return n - 1  # // 5\n"
        let arithmetic = "def count(n):\n    return n // 7\n"
        let loop = "for item in rows:\n    total += item // 3\n"
        for round in [0, 1] {
            let normal = try CodingApplePythonRepair.guidance(round: round, source: plain)
            #expect(try CodingApplePythonRepair.guidance(round: round, source: misleading) == normal)
            #expect(!normal.contains("loop"))
        }
        let calculation = try CodingApplePythonRepair.guidance(round: 0, source: arithmetic)
        #expect(calculation.contains("rounding"))
        #expect(try CodingApplePythonRepair.guidance(round: 0, source: loop) != calculation)
        #expect(try CodingApplePythonRepair.guidance(round: 1, source: loop).contains("loop"))
        let indexed = "for position, item in enumerate(rows):\n    report[item] = position\n"
        let retry = try CodingApplePythonRepair.guidance(round: 0, source: indexed, alternative: true)
        #expect(retry.contains("enumerate") && !retry.contains("report"))
        #expect(try CodingApplePythonRepair.guidance(round: 1, source: indexed).contains("indexed assignment"))
        let comparison = indexed.replacingOccurrences(of: " = position", with: " == position")
        #expect(try !CodingApplePythonRepair.guidance(round: 1, source: comparison).contains("indexed assignment"))
        let quoted = "description = 'for position, item in enumerate(rows):'\n# " + indexed
        #expect(try !CodingApplePythonRepair.guidance(round: 0, source: quoted, alternative: true).contains("enumerate"))
    }

    @Test func failureExcerptBoundsLargeReportsAndPreservesUTF8() {
        let line = "AssertionError: " + String(repeating: "한", count: 45)
        let failed = CodingWorkflowEvidence(status: 1, command: "check", output: String(repeating: line + "\n", count: 35))
        let excerpt = CodingApplePythonRepair.diagnostics(failed)
        #expect(!excerpt.isEmpty && excerpt.utf8.count <= 1536)
        #expect(excerpt.split(separator: "\n").allSatisfy { $0 == line })
        let other = CodingWorkflowEvidence(status: 1, command: "check", output: String(repeating: "🙂", count: 4096))
        #expect(CodingApplePythonRepair.diagnostics(other) == other.excerpt(limit: 1024))
    }

    @Test func compactRequestBindsExactFailuresAndOnlyExplicitReferences() throws {
        let disk = ScratchProject()
        defer { disk.cleanup() }
        let reviewed = try draft(disk)
        let log = """
            FAIL: test_cost
            File "/private/unrelated/directory/file.py", line 1
                self.assertEqual(cost(2), 4)
            AssertionError: 1 != 4
            """
        let evidence = CodingWorkflowEvidence(status: 1, command: reviewed.command.commandLine, output: log, execution: .positive(1))
        let clientID = UUID()
        func request(_ input: CodingWorkflowEvidence, round: Int = 0, include: Bool = false) throws -> CodingPreparedModelRequest {
            try CodingApplePythonRepair.request(draft: reviewed, evidence: input, includeProtected: include,
                session: nil, clientID: clientID, round: round)
        }
        let first = try request(evidence)
        #expect(first.prompt.contains("self.assertEqual(cost(2), 4)\nAssertionError: 1 != 4"))
        #expect(!first.prompt.contains("unrelated") && !first.prompt.contains("PROTECTED_TEST_TEXT"))
        #expect(first.prompt.contains(reviewed.selection.question) && first.prompt.contains(reviewed.selection.files[0].text))
        let authorized = CodingModelConsent(reviewed: first)
        let withTests = try request(evidence, include: true)
        #expect(withTests.prompt.contains("PROTECTED_TEST_TEXT"))
        #expect(!authorized.permits(withTests))
        #expect(try !authorized.permits(request(evidence, round: 1)))
        #expect(try !authorized.permits(request(.init(status: 1, command: evidence.command, output: "TypeError: changed"))))
        for wrong in [CodingWorkflowEvidence(status: 0, command: evidence.command, output: "ok", execution: .positive(1)),
                      .init(status: 1, command: "different command", output: log),
                      .init(status: 1, command: evidence.command, output: log, execution: .noTests),
                      .init(status: 1, command: evidence.command, output: log, execution: .reviewedSourceChanged)] {
            #expect(throws: ProjectProblem.self) { try request(wrong) }
        }
        #expect(throws: ProjectProblem.self) { try request(evidence, round: CodingWorkflowDraft.maxRepairRounds + 1) }
    }

    @Test func fullFileModeCannotExpandScopeOrBypassVerificationOnly() throws {
        let disk = ScratchProject()
        defer { disk.cleanup() }
        for reviewed in try [draft(disk, names: ["first.py", "second.py"]), draft(disk, names: ["main.swift"]),
                             draft(disk, source: "\u{feff}  \n"), draft(disk, source: "# ```python\n"),
                             draft(disk, source: String(repeating: "é", count: 1025)), draft(disk, mode: .verifyOnly)] {
            let failure = CodingWorkflowEvidence(status: 1, command: reviewed.command.commandLine, output: "FAIL")
            #expect(throws: ProjectProblem.self) {
                try CodingApplePythonRepair.request(draft: reviewed, evidence: failure, includeProtected: false,
                    session: nil, clientID: UUID(), round: 0)
            }
            #expect(throws: ProjectProblem.self) {
                try CodingApplePythonRepair.decode("```python\npass\n```", draft: reviewed)
            }
        }
    }
}
