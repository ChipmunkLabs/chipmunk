import Foundation
import Testing
@testable import ChipmunkApp

struct StarterCodingProjectTests {
    @Test func exactFreshDestinationCreatedAndCannotOverwriteOrReplay() throws {
        let fixture = ScratchProject(); defer { fixture.cleanup() }
        try FileManager.default.createDirectory(at: fixture.url, withIntermediateDirectories: true)
        let nonce = UUID()
        let plan = try StarterCodingProject(parent: fixture.url, nonce: nonce)
        #expect(!FileManager.default.fileExists(atPath: plan.destination.path))
        let root = try plan.create()
        #expect(root.url == plan.destination)
        for item in StarterCodingProject.files {
            let file = try root.read(item.id)
            #expect(file.text.utf8.elementsEqual(item.text.utf8))
            #expect(file.mode & 0o777 == 0o600)
        }
        #expect(throws: ProjectProblem.self) { try plan.create() }
        #expect(throws: ProjectProblem.self) { try StarterCodingProject(parent: fixture.url, nonce: nonce) }
        #expect(try root.read("math_demo.py").text == StarterCodingProject.files[0].text)
        let stale = try StarterCodingProject(parent: fixture.url, now: Date.distantPast)
        #expect(throws: ProjectProblem.self) { try stale.create() }
        #expect(!FileManager.default.fileExists(atPath: stale.destination.path))
    }
    @Test func realPracticeFixtureFailsOnlyNamedRegressionThenReviewedFixPasses() async throws {
        let fixture = ScratchProject(); defer { fixture.cleanup() }
        try FileManager.default.createDirectory(at: fixture.url, withIntermediateDirectories: true)
        let plan = try StarterCodingProject(parent: fixture.url)
        let root = try plan.create()
        let initial = try root.read("math_demo.py")
        let test = try root.read("test_math_demo.py")
        let command = try #require(ProjectCheck.python.catalogProcess(in: root, filter: "test_above", source: test))
        let baseline = try await command.run()
        #expect(baseline.status != 0 && baseline.reviewedSourceUnchanged == true)
        let observation = ProjectTestObservation.examine(requestID: UUID(), commandLine: command.commandLine,
            runner: .python, actualExit: baseline.status, output: baseline.text, reviewedSource: test, reviewedName: "test_above")
        #expect(observation.execution == .positive(1))
        let fixed = initial.text.replacingOccurrences(of: "return max(low, value)", with: "return min(high, max(low, value))")
        #expect(fixed != initial.text)
        let edit = try ProjectEdit(file: initial, replacement: fixed)
        _ = try root.replace(edit)
        let result = try await command.run()
        #expect(result.status == 0 && result.reviewedSourceUnchanged == true)
        let all = try #require(ProjectCheck.python.process(in: root))
        let full = try await all.run()
        #expect(full.status == 0 && full.text.contains("Ran 3 tests"))
    }
}
