import Foundation
import Darwin
import Testing
@testable import ChipmunkApp

struct ProjectGitNewDestinationTests {
    private func baseline(_ f: ScratchProject) async throws -> ProjectFolderScope {
        try f.write("tracked.txt", "fixture\n")
        try f.write("src/keep.txt", "fixture\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "--", "tracked.txt", "src/keep.txt"])
        let tree = try await f.git(["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let head = try await f.git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit-tree", tree, "-m", "Fixture"]).trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await f.git(["update-ref", "refs/heads/sample", head])
        return try ProjectFolderScope(f.url)
    }

    @Test func nonexistentDestinationsUseExactRootNestedNegationAndLocalExcludeRules() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let root = try await baseline(f)
        try f.write(".gitignore", "ignored.txt\n!src/ignored.txt\n")
        try f.write("src/.gitignore", "nested-ignored.txt\n")
        try f.write(".git/info/exclude", "locally-ignored.txt\n")
        let index = try await ProjectIndex.load(root)
        #expect(index.issue == nil)
        await #expect(throws: ProjectProblem.self) { try await index.reviewNewDestination("ignored.txt") }
        await #expect(throws: ProjectProblem.self) { try await index.reviewNewDestination("src/nested-ignored.txt") }
        await #expect(throws: ProjectProblem.self) { try await index.reviewNewDestination("locally-ignored.txt") }
        let negated = try await index.reviewNewDestination("src/ignored.txt")
        try negated.validateBeforePublication(root: root, path: "src/ignored.txt")
        let spaced = try await index.reviewNewDestination("src/new file.txt")
        try spaced.validateBeforePublication(root: root, path: "src/new file.txt")
        let dash = try await index.reviewNewDestination("-option.txt")
        try dash.validateBeforePublication(root: root, path: "-option.txt")
        #expect(!FileManager.default.fileExists(atPath: f.url.appendingPathComponent("src/ignored.txt").path))
        #expect(!FileManager.default.fileExists(atPath: f.url.appendingPathComponent("src/new file.txt").path))
    }

    @Test func staleRuleNestedGitMarkerParentReplacementOrTrackedDeletionRefuseCreation() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let root = try await baseline(f)
        let index = try await ProjectIndex.load(root)
        let initial = try await index.reviewNewDestination("src/new.txt")
        try f.write("src/.gitignore", "new.txt\n")
        #expect(throws: ProjectProblem.self) { try initial.validateBeforePublication(root: root, path: "src/new.txt") }
        await #expect(throws: ProjectProblem.self) { try await index.reviewNewDestination("src/new.txt") }
        try f.write("src/.gitignore", "different.txt\n")
        let next = try await index.reviewNewDestination("src/new.txt")
        try f.write("src/.git", "gitdir: /not-authorized\n")
        #expect(throws: ProjectProblem.self) { try next.validateBeforePublication(root: root, path: "src/new.txt") }
        await #expect(throws: ProjectProblem.self) { try await index.reviewNewDestination("src/new.txt") }
        try FileManager.default.removeItem(at: f.url.appendingPathComponent("src/.git"))
        let parent = try await index.reviewNewDestination("src/new.txt")
        try FileManager.default.moveItem(at: f.url.appendingPathComponent("src"), to: f.url.appendingPathComponent("old-src"))
        try f.write("src/.gitignore", "different.txt\n")
        #expect(throws: ProjectProblem.self) { try parent.validateBeforePublication(root: root, path: "src/new.txt") }
        try FileManager.default.removeItem(at: f.url.appendingPathComponent("tracked.txt"))
        await #expect(throws: ProjectProblem.self) { try await index.reviewNewDestination("tracked.txt") }
    }

    @Test func localConfigurationChangeInvalidatesReviewedDestination() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let root = try await baseline(f)
        let index = try await ProjectIndex.load(root)
        let reviewed = try await index.reviewNewDestination("src/new.txt")
        let config = f.url.appendingPathComponent(".git/config")
        var bytes = try Data(contentsOf: config)
        bytes.append(Data("\n[user]\n name = New local owner label\n".utf8))
        try bytes.write(to: config)
        #expect(throws: ProjectProblem.self) { try reviewed.validateBeforePublication(root: root, path: "src/new.txt") }
        let fresh = try await index.reviewNewDestination("src/new.txt")
        #expect(fresh != reviewed)
        try fresh.validateBeforePublication(root: root, path: "src/new.txt")
    }

    @Test func actualStoredUnicodeParentRenameInvalidatesReceiptAndFormerPathCannotBeReviewed() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let nfc = "caf\u{00E9}", nfd = "cafe\u{0301}"
        // Foundation URL construction is not proof of the raw name stored
        // by a normalization-insensitive filesystem. Create and rename the
        // parent with exact POSIX components, and review the spelling the
        // opened directory actually reports.
        try f.write("keep.txt", "fixture")
        let root = try ProjectFolderScope(f.url)
        let fd = try root.openRoot(); defer { close(fd) }
        try #require(mkdirat(fd, nfc, 0o700) == 0)
        func storedName(_ candidates: [String]) -> String? {
            for candidate in candidates {
                let opened = openat(fd, candidate, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if opened >= 0 {
                    let exact = ProjectFolderScope.descriptorMatchesPath(opened, absolute: root.absoluteSourcePath(candidate))
                    close(opened)
                    if exact { return candidate }
                }
            }
            return nil
        }
        let initial = try #require(storedName([nfc, nfd]), "Could not identify the initial stored Unicode parent.")
        let index = try await ProjectIndex.load(root)
        let receipt = try await index.reviewNewDestination(initial + "/new.txt")
        let alternate = initial.utf8.elementsEqual(nfc.utf8) ? nfd : nfc
        try #require(renameat(fd, initial, fd, alternate) == 0, "The Unicode parent rename did not succeed.")
        var observed = try #require(storedName([nfc, nfd]), "Could not identify the Unicode parent after rename.")
        if observed.utf8.elementsEqual(initial.utf8) {
            // Some filesystems normalize names rather than retaining the
            // requested alternate spelling. A successful syscall alone is
            // not evidence of a raw rename. Exercise a distinct Unicode
            // name instead on those filesystems.
            let replacement = observed + "-renamed"
            try #require(renameat(fd, observed, fd, replacement) == 0)
            observed = try #require(storedName([nfc + "-renamed", nfd + "-renamed"]))
        }
        #expect(!observed.utf8.elementsEqual(initial.utf8))
        #expect(throws: ProjectProblem.self) { try receipt.validateBeforePublication(root: root, path: initial + "/new.txt") }
        await #expect(throws: ProjectProblem.self) { try await index.reviewNewDestination(initial + "/new.txt") }
        let fresh = try await index.reviewNewDestination(observed + "/new.txt")
        #expect(fresh != receipt)
        try fresh.validateBeforePublication(root: root, path: observed + "/new.txt")
    }

    @Test func plainScopeCannotBecomeGitOrDiscloseAnUnknownParent() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("src/keep.txt", "fixture\n")
        let root = try ProjectFolderScope(f.url)
        let index = try await ProjectIndex.load(root)
        let receipt = try await index.reviewNewDestination("src/new.txt")
        try receipt.validateBeforePublication(root: root, path: "src/new.txt")
        try f.write("src/new.txt", "exact published fixture\n")
        try receipt.validateAfterPublication(root: root, path: "src/new.txt")
        try FileManager.default.removeItem(at: f.url.appendingPathComponent("src/new.txt"))
        await #expect(throws: ProjectProblem.self) { try await index.reviewNewDestination("missing/new.txt") }
        _ = try await f.git(["init", "--quiet"])
        #expect(throws: ProjectProblem.self) { try receipt.validateBeforePublication(root: root, path: "src/new.txt") }
        await #expect(throws: ProjectProblem.self) { try await index.reviewNewDestination("src/new.txt") }
    }
}
