import Foundation
import Darwin
import Testing
@testable import ChipmunkApp

struct ProjectEditLeaseStressTests {
    @Test func retainedOpenFileDescriptionFromCompletedEditCannotBlockFreshInverse() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("source.swift", "\u{FEFF}let value = 0\r\n")
        let root = try ProjectFolderScope(f.url)
        let baseline = try root.read("source.swift")
        let edit = try ProjectEdit(file: baseline, replacement: "\u{FEFF}let value = 1\n")
        var retained: Int32 = -1
        defer { if retained >= 0 { close(retained) } }
        // A duplicated open file description has the same advisory lock
        // lifetime as a descriptor inherited during process creation. Keep
        // only this operation's disposable staged descriptor alive; no
        // subprocess, unrelated descriptor or user file is accessed.
        let applied = try root.replace(edit, retainCandidateDescriptorForTest: { fd in
            retained = dup(fd)
            try #require(retained >= 0)
        })
        try #require(retained >= 0)
        let current = try root.read("source.swift")
        #expect(current.sameVersion(as: applied))
        let undo = try ProjectEdit(file: current, exactReplacement: baseline.text)
        let restored = try root.replace(undo)
        #expect(Data(restored.text.utf8) == Data(baseline.text.utf8))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_EDIT_LEASE_STRESS"] == "1"))
    func reviewedImmediateInverseWhileFixedLocalChildProcessesSpawn() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("source.swift", "\u{FEFF}let value = 0\r\n")
        let root = try ProjectFolderScope(f.url)
        let baseline = try root.read("source.swift")
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask { try await Self.spawnFixedChildren(in: f.url) }
            }
            group.addTask { try Self.exerciseImmediateInverses(root: root, baseline: baseline) }
            try await group.waitForAll()
        }
        #expect(try Data(contentsOf: f.url.appendingPathComponent("source.swift")) == Data(baseline.text.utf8))
    }

    // Keep the optimizer from inlining the full assertion and edit loops
    // into a nested task-group coroutine. Workload and concurrency are unchanged.
    @inline(never)
    private static func spawnFixedChildren(in directory: URL) async throws {
        for _ in 0..<25 {
            let result = try await ProjectProcess(executable: "/usr/bin/git", arguments: ["--version"],
                                                  directory: directory, git: true).run()
            try #require(result.status == 0)
        }
    }

    @inline(never)
    private static func exerciseImmediateInverses(root: ProjectFolderScope, baseline: ProjectFile) throws {
        for index in 1...80 {
            let before = try root.read("source.swift")
            let edit = try ProjectEdit(file: before, replacement: "\u{FEFF}let value = \(index)\n")
            let applied = try root.replace(edit)
            let current = try root.read("source.swift")
            try #require(current.sameVersion(as: applied))
            let undo = try ProjectEdit(file: current, exactReplacement: baseline.text)
            do {
                let restored = try root.replace(undo)
                try #require(Data(restored.text.utf8) == Data(baseline.text.utf8))
            } catch {
                Issue.record("Immediate inverse failed at iteration \(index): \(error.localizedDescription)")
                throw error
            }
        }
    }

}
