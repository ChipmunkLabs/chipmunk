import CryptoKit
import Darwin
import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectGitReviewCheckpointTests {
    private func sample() async throws -> ProjectGitPatchReview {
        let changes: [ProjectGitPatchExport.Change] = [
            .init(path: "source/quoted \"é\".txt",
                  before: .init(text: "untouched full text\r\nold without final newline", mode: "100644"),
                  after: .init(text: "untouched full text\r\nnew\n", mode: "100755")),
            .init(path: "empty.txt", before: nil, after: .init(text: "", mode: "100644")),
            .init(path: "removed.txt", before: .init(text: "remove me", mode: "100644"), after: nil)
        ]
        return ProjectGitPatchReview(title: "Committed comparison", context: "abc → def",
            patch: try await ProjectGitPatchExport.generate(changes), manifest: "Recorded source summary\nabc → def")
    }

    /// Re-signing a forged payload tests the semantic checks rather than
    /// merely detecting corruption of the envelope digest.
    private func edit(_ bytes: Data, _ alter: (inout [String: Any]) throws -> Void) throws -> Data {
        var doc = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var payload = try #require(doc["payload"] as? [String: Any])
        try alter(&payload)
        let encoded = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
        doc["payload"] = payload
        doc["payloadSHA256"] = digest(encoded)
        return try JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    @Test func checkpointReplayRecoversCompleteRawVersionsAndProducesIdenticalVerifiedPatch() async throws {
        let review = try await sample()
        let packet = try ProjectGitReviewCheckpoint.capture(review)
        let duplicate = try ProjectGitReviewCheckpoint.capture(review)
        #expect(packet.archivedBytes == duplicate.archivedBytes && packet.checksum == duplicate.checksum)
        let reopened = try await ProjectGitReviewCheckpoint.reopen(packet.archivedBytes)
        #expect(reopened.checksum == packet.checksum)
        #expect(reopened.patch.data == review.patch.data && reopened.patch.digest == review.patch.digest)
        #expect(reopened.patch.changes == review.patch.changes)
        #expect(reopened.entries.first?.before?.bytes == Data("untouched full text\r\nold without final newline".utf8))
        #expect(reopened.entries.first?.after?.mode == "100755")
        #expect(reopened.entries[1].before == nil && reopened.entries[1].after?.bytes == Data())
        #expect(reopened.entries[2].after == nil && reopened.entries[2].before?.bytes == Data("remove me".utf8))
        #expect(reopened.sourceSummary == review.manifest)
    }

    @Test func damagedEnvelopeAndNoncanonicalDuplicateUnknownFieldsAreRejected() async throws {
        let packet = try ProjectGitReviewCheckpoint.capture(try await sample())
        let truncated = Data(packet.archivedBytes.dropLast())
        await #expect(throws: ProjectProblem.self) { try await ProjectGitReviewCheckpoint.reopen(truncated) }
        let suffix = Data(" ".utf8)
        await #expect(throws: ProjectProblem.self) { try await ProjectGitReviewCheckpoint.reopen(packet.archivedBytes + suffix) }
        var doc = try #require(JSONSerialization.jsonObject(with: packet.archivedBytes) as? [String: Any])
        doc["payloadSHA256"] = String(repeating: "0", count: 64)
        let damaged = try JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys, .withoutEscapingSlashes])
        await #expect(throws: ProjectProblem.self) { try await ProjectGitReviewCheckpoint.reopen(damaged) }
        doc["payloadSHA256"] = packet.checksum; doc["unknown"] = "hidden data"
        let unknown = try JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys, .withoutEscapingSlashes])
        await #expect(throws: ProjectProblem.self) { try await ProjectGitReviewCheckpoint.reopen(unknown) }
        let duplicate = Data("{\"payloadSHA256\":\"\(packet.checksum)\",".utf8) + packet.archivedBytes.dropFirst()
        await #expect(throws: ProjectProblem.self) { try await ProjectGitReviewCheckpoint.reopen(duplicate) }
    }

    @Test func forgedPayloadWithRecomputedDigestsCannotReplayTraversalOrDifferentPatch() async throws {
        let packet = try ProjectGitReviewCheckpoint.capture(try await sample())
        for path in ["../outside.txt", "/private.txt", ".git/config", ".env", "secret.pem"] {
            let forged = try edit(packet.archivedBytes) { payload in
                var entries = try #require(payload["entries"] as? [[String: Any]])
                entries[0]["path"] = path; payload["entries"] = entries
            }
            await #expect(throws: ProjectProblem.self) { try await ProjectGitReviewCheckpoint.reopen(forged) }
        }
        let unsafePatch = Data("diff --git a/../outside b/../outside\nnew file mode 100644\n".utf8)
        let forgedPatch = try edit(packet.archivedBytes) { payload in
            payload["patchBytes"] = unsafePatch.base64EncodedString(); payload["patchSHA256"] = digest(unsafePatch)
        }
        await #expect(throws: ProjectProblem.self) { try await ProjectGitReviewCheckpoint.reopen(forgedPatch) }
        let forgedVersionHash = try edit(packet.archivedBytes) { payload in
            var entries = try #require(payload["entries"] as? [[String: Any]])
            var before = try #require(entries[0]["before"] as? [String: Any])
            before["bytes"] = Data("altered bytes".utf8).base64EncodedString()
            entries[0]["before"] = before; payload["entries"] = entries
        }
        await #expect(throws: ProjectProblem.self) { try await ProjectGitReviewCheckpoint.reopen(forgedVersionHash) }
        let forgedMode = try edit(packet.archivedBytes) { payload in
            var entries = try #require(payload["entries"] as? [[String: Any]])
            var before = try #require(entries[0]["before"] as? [String: Any])
            before["mode"] = "120000"
            entries[0]["before"] = before; payload["entries"] = entries
        }
        await #expect(throws: ProjectProblem.self) { try await ProjectGitReviewCheckpoint.reopen(forgedMode) }
    }

    @Test func checkpointFileAccessIsBoundedExclusiveAndDoesNotFollowSymlinks() async throws {
        #expect(!ProjectFolderScope.permitted("review.chipgitreview"))
        #expect(!ProjectFolderScope.permitted("nested/REVIEW.CHIPGITREVIEW"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let packet = try ProjectGitReviewCheckpoint.capture(try await sample())
        let url = folder.appendingPathComponent("review.chipgitreview")
        try packet.writeNew(to: url)
        var info = stat()
        #expect(lstat(url.path, &info) == 0 && info.st_mode & 0o777 == 0o600)
        #expect(try ProjectGitReviewCheckpoint.read(from: url) == packet.archivedBytes)
        #expect(throws: ProjectProblem.self) { try packet.writeNew(to: url) }
        let link = folder.appendingPathComponent("link.chipgitreview")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        #expect(throws: ProjectProblem.self) { try ProjectGitReviewCheckpoint.read(from: link) }
        #expect(throws: ProjectProblem.self) { try packet.writeNew(to: link) }
        let oversized = folder.appendingPathComponent("oversized.chipgitreview")
        try Data(repeating: 65, count: ProjectGitReviewCheckpoint.byteLimit + 1).write(to: oversized)
        #expect(throws: ProjectProblem.self) { try ProjectGitReviewCheckpoint.read(from: oversized) }
        await #expect(throws: ProjectProblem.self) { try await ProjectGitReviewCheckpoint.reopen(Data(repeating: 65, count: ProjectGitReviewCheckpoint.byteLimit + 1)) }
        #expect(try Data(contentsOf: url) == packet.archivedBytes)
    }

    @Test func forgedExcessRawVersionsFailBeforeReplay() async throws {
        let packet = try ProjectGitReviewCheckpoint.capture(try await sample())
        let forged = try edit(packet.archivedBytes) { payload in
            let source = Data(repeating: 65, count: ProjectFolderScope.maxBytes)
            let version: [String: Any] = ["bytes": source.base64EncodedString(), "mode": "100644", "sha256": digest(source)]
            payload["entries"] = (0..<9).map { ["path": "large-\($0).txt", "before": version] as [String: Any] }
        }
        #expect(forged.count < ProjectGitReviewCheckpoint.byteLimit)
        await #expect(throws: ProjectProblem.self) { try await ProjectGitReviewCheckpoint.reopen(forged) }
    }
}
