import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct NativeNodeNamedCheckTests {
    @Test func nodeTAPFilePlaceholderCannotProveNamedExecution() {
        let command = "/opt/homebrew/bin/node --test --test-reporter=tap --test-name-pattern '^AdditionRegression$'"
        func observation(_ output: String, exit: Int32 = 0) -> ProjectTestObservation.Execution {
            ProjectTestObservation.examine(requestID: UUID(), commandLine: command, runner: .nodeTest,
                                           actualExit: exit, output: output).execution
        }
        #expect(observation("TAP version 13\n1..0\n# Subtest: AdditionRegression.test.js\nok 1 - AdditionRegression.test.js\n# tests 1\n# pass 1") == .noTests)
        #expect(observation("ok 1 - AdditionRegression\n# tests 1\n# pass 1") == .positive(1))
        #expect(observation("not ok 1 - AdditionRegression\n# tests 1\n# fail 1", exit: 1) == .positive(1))
        #expect(observation("ok 1 - AdditionRegression # SKIP name did not match\n# tests 1\n# skipped 1") == .noTests)
        #expect(observation("not ok 1 - other.test.js\n# fail 1", exit: 1) == .unconfirmed)
        #expect(observation("ok 1 - AdditionRegressionExtra\n# tests 1\n# pass 1") == .unconfirmed)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_NODE_NAMED_FIXTURE"] == "1"))
    func actualNamedNativeNodeCheckFailsRepairsPassesAndRejectsZeroMatch() async throws {
        let project = ScratchProject()
        defer { project.cleanup() }
        try project.write("package.json", #"{"name":"chipmunk-node-fixture","private":true,"type":"module"}"#)
        let broken = "export function add(a, b) { return a - b; }\n"
        try project.write("math.js", broken)
        try project.write("math.test.js", """
            import test from 'node:test';
            import assert from 'node:assert/strict';
            import { add } from './math.js';
            test('AdditionRegression', () => assert.equal(add(2, 3), 5));
            test('UnrelatedRegression', () => assert.equal(1, 2));
            """)
        let root = try ProjectFolderScope(project.url)
        let command = try #require(ProjectCheck.nodeTest.process(in: root, filter: "AdditionRegression"))
        #expect(command.arguments == ["--test", "--test-reporter=tap", "--test-name-pattern", "^AdditionRegression$"])
        #expect(ProjectCheck.permits(command, in: root))
        #expect(ProjectCheck.nodeTest.process(in: root, filter: "anything.*") == nil)
        func observed(_ result: ProjectProcess.Result, process: ProjectProcess = command) -> ProjectTestObservation.Execution {
            ProjectTestObservation.examine(requestID: UUID(), commandLine: process.commandLine,
                                           runner: .nodeTest, actualExit: result.status, output: result.text).execution
        }
        let baseline = try await command.run()
        print("NATIVE NODE baseline exit=\(baseline.status)\n\(baseline.text)")
        #expect(baseline.status != 0 && observed(baseline) == .positive(1))
        #expect(!baseline.text.contains("UnrelatedRegression"))
        let file = try root.read("math.js")
        _ = try root.replace(ProjectEdit(file: file, replacement: broken.replacingOccurrences(of: "a - b", with: "a + b")))
        let verified = try await command.run()
        print("NATIVE NODE verified exit=\(verified.status)\n\(verified.text)")
        #expect(verified.status == 0 && observed(verified) == .positive(1))
        #expect(!verified.text.contains("UnrelatedRegression"))
        let noMatch = try #require(ProjectCheck.nodeTest.process(in: root, filter: "DefinitelyNotPresent"))
        let none = try await noMatch.run()
        print("NATIVE NODE no-match exit=\(none.status)\n\(none.text)")
        #expect(none.status == 0 && observed(none, process: noMatch) == .noTests)
    }
}
