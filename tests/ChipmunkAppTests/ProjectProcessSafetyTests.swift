import Darwin
import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectProcessSafetyTests {
    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func python(_ code: String, in folder: URL, timeout: TimeInterval = 5,
                        limit: Int = 256 * 1024) -> ProjectProcess {
        ProjectProcess(executable: "/usr/bin/python3", arguments: ["-c", code], directory: folder,
                       timeout: timeout, byteLimit: limit)
    }

    // All child code is a disposable fixture in a unique temporary folder.
    // The child waits long enough to distinguish actual group cleanup from
    // merely cancelling the parent or returning while its work continues.
    private let childFixture = """
        import os, time
        pid = os.fork()
        if pid == 0:
            open("ready", "w").close()
            time.sleep(2)
            open("escaped", "w").close()
            os._exit(0)
        while not os.path.exists("ready"):
            time.sleep(0.01)
        """

    private func waitForChild(_ folder: URL) async throws {
        let ready = folder.appendingPathComponent("ready").path
        for _ in 0..<200 {
            if FileManager.default.fileExists(atPath: ready) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Synthetic child never started")
    }

    @Test func timeoutAndOutputCapStopTheirOwnChildGroups() async throws {
        for mode in ["timeout", "output"] {
            let folder = try temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let code = childFixture + (mode == "timeout" ? "\ntime.sleep(10)" : "\nprint('x' * 200000, flush=True)\ntime.sleep(10)")
            let command = python(code, in: folder, timeout: mode == "timeout" ? 1 : 5, limit: 1024)
            do {
                _ = try await command.run()
                Issue.record("Expected bounded execution failure")
            } catch let problem as ProjectProblem {
                #expect(problem.reason.contains(mode == "timeout" ? "timed out" : "output limit"))
            }
            #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("ready").path))
            try await Task.sleep(for: .seconds(2.1))
            #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("escaped").path))
        }
    }

    @Test func cancellationStopsChildrenButNotAnotherCommandGroup() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let stopped = Task { try await python(childFixture + "\ntime.sleep(10)", in: folder).run() }
        try await waitForChild(folder)
        let independent = Task {
            try await python("import time; time.sleep(1.1); print('unrelated survived')", in: folder).run()
        }
        stopped.cancel()
        await #expect(throws: CancellationError.self) { _ = try await stopped.value }
        let result = try await independent.value
        #expect(result.status == 0 && result.text.contains("unrelated survived"))
        try await Task.sleep(for: .seconds(1.1))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("escaped").path))
    }

    @Test func exitedLeaderWithOpenChildPipeIsNotSuccessful() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let started = ProcessInfo.processInfo.systemUptime
        do {
            _ = try await python(childFixture + "\nos._exit(0)", in: folder).run()
            Issue.record("Leader exited while its child's output was still open")
        } catch let problem as ProjectProblem {
            #expect(problem.reason.contains("output did not close"))
        }
        #expect(ProcessInfo.processInfo.systemUptime - started < 4)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("ready").path))
        try await Task.sleep(for: .seconds(2.1))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("escaped").path))
    }

    @Test func exitCodesOutputAndSignalFailuresAreTruthful() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let result = try await python("import sys; sys.stdout.write('x'*50000); sys.stderr.write('last'); sys.exit(7)",
                                      in: folder).run()
        #expect(result.status == 7)
        #expect(result.data.count == 50_004 && result.text.contains("last"))
        let full = try await python("print('abc', end='')", in: folder, limit: 3).run()
        #expect(full.status == 0 && full.text == "abc")
        do {
            _ = try await python("import os, signal; os.kill(os.getpid(), signal.SIGTERM)", in: folder).run()
            Issue.record("A signal termination must not appear as a normal exit")
        } catch let problem as ProjectProblem {
            #expect(problem.reason.contains("terminated by signal"))
        }
        let ambient = try await python("import os,sys; assert not any(k in os.environ for k in ('OPENAI_API_KEY','GITHUB_TOKEN','GIT_DIR','SSH_AUTH_SOCK')); assert sys.stdin.read()==''; print('clean')",
                                       in: folder).run()
        #expect(ambient.status == 0 && ambient.text == "clean\n")
    }
}
