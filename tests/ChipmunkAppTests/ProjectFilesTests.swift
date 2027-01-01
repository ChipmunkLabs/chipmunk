import Foundation
import Testing
@testable import ChipmunkApp

struct ScratchProject {
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var url: URL { parent.appendingPathComponent("Example project") }
    func write(_ name: String, _ text: String) throws {
        let file = url.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }
    func git(_ arguments: [String]) async throws -> String {
        let result = try await ProjectProcess(executable: "/usr/bin/git", arguments: arguments, directory: url, git: true).run()
        try #require(result.status == 0)
        return result.text
    }
    func cleanup() { try? FileManager.default.removeItem(at: parent) }
}

struct ProjectFilesTests {
    @Test func searchProtectsLinksHiddenFilesAndPathsOutsideTheRoot() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("Sources/File.swift", "one\nlet café = true\nthree")
        try f.write(".env.local", "not a real secret")
        try f.write("test.pem", "key")
        try f.write("vendor/lib.h", "third-party")
        try f.write("outside.txt", "moved")
        let other = f.parent.appendingPathComponent("out")
        try FileManager.default.moveItem(at: f.url.appendingPathComponent("outside.txt"), to: other)
        try FileManager.default.createSymbolicLink(at: f.url.appendingPathComponent("link"), withDestinationURL: other)
        try FileManager.default.createSymbolicLink(at: f.url.appendingPathComponent("parent"), withDestinationURL: f.parent)
        try FileManager.default.linkItem(at: other, to: f.url.appendingPathComponent("alias"))
        let root = try ProjectFolderScope(f.url)
        let view = try await ProjectIndex.load(root)
        #expect(view.entries.map(\.id) == ["Sources/File.swift"])
        let results = try await view.search("CAFE", inside: true, changedOnly: false)
        #expect(results.0.first?.line == 2)
        for path in ["../out", "/out", "link", "parent/out", "alias", ".env.local", "test.pem", "vendor/lib.h"] {
            #expect(throws: (any Error).self) { try root.read(path) }
        }
        try FileManager.default.moveItem(at: f.url, to: f.parent.appendingPathComponent("old"))
        try f.write("Sources/File.swift", "replacement")
        #expect(throws: (any Error).self) { try root.read("Sources/File.swift") }
    }

    @Test func inspectLocalTreeWithoutChangingGitIndexOrFiles() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("Docs/My note.md", "old value\n")
        try f.write("test.txt", "unchanged\n")
        try f.write("gone.txt", "delete\n")
        try f.write(".gitignore", "generated.txt\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "--", "Docs/My note.md", "test.txt", "gone.txt"])
        // Point this disposable fixture directly at a tree. No commit or account required.
        let tree = try await f.git(["write-tree"])
        try f.write(".git/HEAD", tree)
        try f.write("Docs/My note.md", "new value\n")
        try f.write("new.txt", "local\n")
        try f.write("generated.txt", "ignore me\n")
        try FileManager.default.removeItem(at: f.url.appendingPathComponent("gone.txt"))
        let root = try ProjectFolderScope(f.url)
        let index = try await ProjectIndex.load(root)
        #expect(index.issue == nil)
        #expect(index.branch != nil)
        let entry = try #require(index.changes.first { $0.id == "Docs/My note.md" })
        #expect(entry.change == .modified)
        #expect(index.changes.first { $0.id == "gone.txt" }?.change == .deleted)
        #expect(index.changes.first { $0.id == "new.txt" }?.change == .untracked)
        #expect(index.changes.count == 3)
        #expect(!index.entries.contains { $0.id == "generated.txt" })
        let patch = try await index.difference(for: entry, current: root.read(entry.id))
        #expect(patch?.files.first?.text.contains("-old value") == true)
        #expect(patch?.files.first?.text.contains("+new value") == true)
        #expect(try await f.git(["write-tree"]) == tree)
        #expect(try root.read(entry.id).text == "new value\n")
    }

    @Test func oversizedBinaryAndPrivateKeyFilesAreNotRead() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("huge.log", String(repeating: "x", count: ProjectFolderScope.maxBytes + 1))
        try f.write("binary.txt", "abc\u{0}abc")
        try f.write("example.txt", "-----BEGIN PRIVATE KEY-----")
        let root = try ProjectFolderScope(f.url)
        for name in ["huge.log", "binary.txt", "example.txt"] {
            #expect(throws: (any Error).self) { try root.read(name) }
        }
    }
}
