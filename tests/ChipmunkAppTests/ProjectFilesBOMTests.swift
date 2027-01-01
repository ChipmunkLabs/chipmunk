import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectFilesBOMTests {
    @Test func utf8BOMIsExactSourceBytesAndInvalidPrivateOrNULTextStillRefused() throws {
        let bom = Data([0xEF, 0xBB, 0xBF])
        let input = bom + Data("let café = true\r\n".utf8)
        let decoded = try #require(ProjectFolderScope.text(input))
        #expect(Data(decoded.utf8) == input && decoded.unicodeScalars.first?.value == 0xFEFF)
        #expect(ProjectFolderScope.text(bom).map { Data($0.utf8) } == bom)
        #expect(ProjectFolderScope.text(Data([0xEF, 0xBB])) == nil)
        #expect(ProjectFolderScope.text(bom + Data([0xC0, 0xAF])) == nil)
        #expect(ProjectFolderScope.text(bom + Data([0])) == nil)
        #expect(ProjectFolderScope.text(bom + Data("-----BEGIN PRIVATE KEY-----".utf8)) == nil)
    }

    @Test func realBOMSourceReadReviewedReplaceAndExactInversePreserveEncodingAndRawBytes() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("source.swift", "")
        let url = f.url.appendingPathComponent("source.swift")
        let old = Data([0xEF, 0xBB, 0xBF]) + Data("let value = 1\r\n".utf8)
        try old.write(to: url)
        let root = try ProjectFolderScope(f.url)
        let file = try root.read("source.swift")
        #expect(file.byteCount == old.count && Data(file.text.utf8) == old)
        let replacement = "\u{FEFF}let value = 2\n"
        let edit = try ProjectEdit(file: file, replacement: replacement)
        let expected = Data([0xEF, 0xBB, 0xBF]) + Data("let value = 2\r\n".utf8)
        #expect(Data(edit.replacement.utf8) == expected)
        let applied: ProjectFile
        do { applied = try root.replace(edit) }
        catch { Issue.record("BOM forward transaction failed: \(error)"); throw error }
        #expect(Data(applied.text.utf8) == expected)
        #expect(try Data(contentsOf: url) == expected)
        let fresh = try root.read("source.swift")
        #expect(fresh.sameVersion(as: applied))
        let undo = try ProjectEdit(file: fresh, exactReplacement: file.text)
        let restored: ProjectFile
        do { restored = try root.replace(undo) }
        catch { Issue.record("BOM inverse transaction failed: \(error)"); throw error }
        #expect(restored.byteCount == old.count && Data(restored.text.utf8) == old)
        #expect(try Data(contentsOf: url) == old)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.url.path) == ["source.swift"])
    }

    @Test func leadingBOMFilenameCannotAliasDistinctOrdinarySourceOrGitPath() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let hidden = "\u{FEFF}source.swift", ordinary = "source.swift"
        try f.write(ordinary, "ordinary source\n")
        try f.write(hidden, "separate invisible-name fixture\n")
        let root = try ProjectFolderScope(f.url)
        #expect(try root.list().paths == [ordinary])
        #expect(try root.topLevelTextCandidates(extensions: ["swift"]) == [ordinary])
        #expect(try root.read(ordinary).text == "ordinary source\n")
        #expect(throws: ProjectProblem.self) { try root.read(hidden) }
        #expect((try await ProjectIndex.load(root)).entries.map(\.id) == [ordinary])
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "--", ordinary, hidden])
        func commit() async throws -> String {
            let tree = try await f.git(["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
            return try await f.git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                                    "commit-tree", tree, "-m", "Path fixture"]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let base = try await commit()
        _ = try await f.git(["update-ref", "refs/heads/sample", base])
        try f.write(ordinary, "ordinary changed\n")
        try f.write(hidden, "invisible name changed\n")
        let index = try await ProjectIndex.load(root)
        #expect(index.entries.map(\.id) == [ordinary])
        let service = try ProjectGitChanges(root: root)
        let snapshot = try await service.capture(includeCandidates: true)
        #expect(snapshot.rows(in: .unstaged).map(\.path) == [ordinary])
        let row = try #require(snapshot.rows(in: .unstaged).first)
        let patch = try #require(try await service.difference(row, in: snapshot).patch)
        #expect(patch.text.contains("ordinary changed") && !patch.text.contains("invisible name changed"))
        _ = try await f.git(["add", "--", ordinary, hidden])
        let target = try await commit()
        let history = try ProjectGitHistory(root: root)
        let comparison = try await history.compare(base: base, target: target)
        #expect(comparison.changes.map(\.id) == [ordinary])
        let inventory = try ProjectGitIgnorePolicy.parse(Data(hidden.utf8) + Data([0]))
        #expect(inventory.paths.isEmpty)
    }

    @Test func canonicallyEquivalentGitWorkingTextStillHasExactByteDifference() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let composed = "caf\u{E9}\n", decomposed = "cafe\u{301}\n"
        #expect(composed == decomposed && !composed.utf8.elementsEqual(decomposed.utf8))
        try f.write("source.txt", composed)
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "--", "source.txt"])
        let tree = try await f.git(["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let head = try await f.git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                                    "commit-tree", tree, "-m", "Unicode byte fixture"]).trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await f.git(["update-ref", "refs/heads/sample", head])
        try f.write("source.txt", decomposed)
        let root = try ProjectFolderScope(f.url)
        let index = try await ProjectIndex.load(root)
        let entry = try #require(index.entries.first { $0.id == "source.txt" })
        #expect(entry.change == .modified)
        let patch = try #require(try await index.difference(for: entry, current: root.read(entry.id)))
        let file = try #require(patch.files.first)
        #expect(file.additions == 1 && file.deletions == 1)
        #expect(file.exactLines.values.contains { $0.bytes == Data(composed.utf8) })
        #expect(file.exactLines.values.contains { $0.bytes == Data(decomposed.utf8) })
    }

    @Test func actualGitBOMBlobAndExactPatchExportKeepRawSignature() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("source.swift", "")
        let url = f.url.appendingPathComponent("source.swift")
        let old = Data([0xEF, 0xBB, 0xBF]) + Data("let value = 1\n".utf8)
        let new = Data([0xEF, 0xBB, 0xBF]) + Data("let value = 2\n".utf8)
        try old.write(to: url)
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "--", "source.swift"])
        let tree = try await f.git(["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let head = try await f.git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                                    "commit-tree", tree, "-m", "BOM fixture"]).trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await f.git(["update-ref", "refs/heads/sample", head])
        let oldOID = try await f.git(["rev-parse", "HEAD:source.swift"]).trimmingCharacters(in: .whitespacesAndNewlines)
        try new.write(to: url)
        let root = try ProjectFolderScope(f.url)
        let service = try ProjectGitChanges(root: root)
        let snapshot = try await service.capture()
        let row = try #require(snapshot.rows(in: .unstaged).first)
        #expect(row.before.oid == oldOID)
        #expect(row.after.oid == ProjectIndex.blobID(try root.read("source.swift").text, sha256: false))
        let review = try #require(try await service.difference(row, in: snapshot).patch)
        #expect(review.files.first?.exactLines.values.contains { $0.bytes == old } == true)
        #expect(review.files.first?.exactLines.values.contains { $0.bytes == new } == true)
        let export = try await service.preparePatchExport([row], in: snapshot)
        let change = try #require(export.review.patch.changes.first)
        #expect(change.before?.bytes == old && change.after?.bytes == new)
        #expect(try Data(contentsOf: url) == new)
    }
}
