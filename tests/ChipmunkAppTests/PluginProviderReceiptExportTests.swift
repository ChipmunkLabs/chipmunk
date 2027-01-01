import Darwin
import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct PluginProviderReceiptExportTests {
    private func terminal(_ journal: PluginProviderWriteJournal, project: UUID, action: PluginProviderWriteAction, state: PluginProviderWriteState) throws -> UUID {
        let id = UUID()
        try journal.claim(id: id, project: project, action: action)
        if state != .notSent { try #require(journal.beginDispatch(id)) }
        try #require(journal.finish(id, state: state))
        return id
    }
    private func sample() throws -> PluginProviderReceiptExport {
        var row = PluginProviderWriteRecord(id: UUID(), project: UUID(), action: .githubIssue)
        row.begin(); row.finish(.verified)
        return try .init(records: [row])
    }

    @Test func selectedTerminalMetadataOmitsEveryIdentifierAndWritesExactPrivateBytes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let storage = root.appendingPathComponent("storage"), project = UUID(), other = UUID()
        let journal = PluginProviderWriteJournal(directory: storage)
        let one = try terminal(journal, project: project, action: .gmailSend, state: .verified)
        let two = try terminal(journal, project: project, action: .githubComment, state: .uncertain)
        let foreign = try terminal(journal, project: other, action: .sentryComment, state: .notSent)
        #expect(throws: ReviewedPrivateExportIssue.self) { try journal.reviewExport(project: project, selected: [foreign]) }
        let review = try journal.reviewExport(project: project, selected: [one, two])
        let raw = String(decoding: review.export.bytes, as: UTF8.self)
        for identifier in [one, two, foreign, project, other] { #expect(!raw.lowercased().contains(identifier.uuidString.lowercased())) }
        #expect(!raw.contains("sentryComment") && !raw.contains("project") && !raw.contains("remoteID") && !raw.contains("recipient"))
        let json = try #require(JSONSerialization.jsonObject(with: review.export.bytes) as? [String: Any])
        let rows = try #require(json["records"] as? [[String: Any]])
        #expect(rows.count == 2)
        #expect(Set(rows.compactMap { $0["outcome"] as? String }) == ["verified", "uncertain"])
        #expect(rows.allSatisfy { Set($0.keys).isSubset(of: ["action","adapterRevision","writeContractRevision","approvedAt","dispatchAt","finishedAt","outcome"]) })
        let output = root.appendingPathComponent("receipts.json")
        let destination = try ReviewedPrivateExportDestination.prepare(output, export: review.export)
        try journal.publishExport(review, project: project, destination: destination)
        #expect(try Data(contentsOf: output) == review.export.bytes)
        var info = stat(); #expect(lstat(output.path, &info) == 0 && info.st_mode & 0o777 == 0o600 && info.st_nlink == 1)
        #expect(throws: ReviewedPrivateExportIssue.self) { try ReviewedPrivateExportDestination.prepare(output, export: review.export) }
        #expect(journal.entries(project: project).count == 2 && journal.entries(project: other).count == 1)
    }

    @Test func staleScopeOrClearedRowsNeverPublishAndAppOwnedStorageRefused() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let storage = root.appendingPathComponent("storage"), project = UUID(), journal = PluginProviderWriteJournal(directory: storage)
        let id = try terminal(journal, project: project, action: .linearIssue, state: .notSent)
        let review = try journal.reviewExport(project: project, selected: [id])
        let own = try ReviewedPrivateExportDestination.prepare(storage.appendingPathComponent("not-allowed.json"), export: review.export)
        #expect(throws: ReviewedPrivateExportIssue.self) { try journal.publishExport(review, project: project, destination: own) }
        let output = root.appendingPathComponent("new.json"), destination = try ReviewedPrivateExportDestination.prepare(output, export: review.export)
        #expect(throws: ReviewedPrivateExportIssue.self) { try journal.publishExport(review, project: UUID(), destination: destination) }
        try journal.clear(project: project)
        #expect(throws: ReviewedPrivateExportIssue.self) { try journal.publishExport(review, project: project, destination: destination) }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test func destinationPinAndNoOverwriteRejectMovedParentSymlinkCollisionOrChangedBytes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let bytes = try sample().bytes, output = root.appendingPathComponent("receipt.json")
        let review = try ReviewedPrivateExportDestination.prepare(output, bytes: bytes, fileExtension: "json", limit: 128 * 1024)
        #expect(throws: ReviewedPrivateExportIssue.self) {
            _ = try ReviewedPrivateExportDestination.prepare(URL(fileURLWithPath: root.appendingPathComponent("directory.json").path, isDirectory: true), bytes: bytes, fileExtension: "json", limit: 128 * 1024)
        }
        #expect(throws: ReviewedPrivateExportIssue.self) { try review.publish(Data("different".utf8)) }
        let sentinel = Data("do not overwrite".utf8)
        #expect(throws: ReviewedPrivateExportIssue.self) { try review.publish(bytes, beforePublish: { try sentinel.write(to: output) }) }
        #expect(try Data(contentsOf: output) == sentinel)
        let dangling = root.appendingPathComponent("dangling.json")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: root.appendingPathComponent("missing"))
        #expect(throws: ReviewedPrivateExportIssue.self) { try ReviewedPrivateExportDestination.prepare(dangling, bytes: bytes, fileExtension: "json", limit: 128 * 1024) }
        let parent = root.appendingPathComponent("selected"), moved = root.appendingPathComponent("moved")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let exact = try ReviewedPrivateExportDestination.prepare(parent.appendingPathComponent("new.json"), bytes: bytes, fileExtension: "json", limit: 128 * 1024)
        try FileManager.default.moveItem(at: parent, to: moved)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        #expect(throws: ReviewedPrivateExportIssue.self) { try exact.publish(bytes) }
        #expect(!FileManager.default.fileExists(atPath: parent.appendingPathComponent("new.json").path))
        #expect(!FileManager.default.fileExists(atPath: moved.appendingPathComponent("new.json").path))
    }

    @Test func unknownStageAndPostPublicationSubstitutionRemainForInspection() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let bytes = try sample().bytes, target = root.appendingPathComponent("new.json")
        let review = try ReviewedPrivateExportDestination.prepare(target, bytes: bytes, fileExtension: "json", limit: 128 * 1024)
        let unknown = Data("unknown staged replacement".utf8)
        do {
            try review.publish(bytes, beforePublish: {
                let entries = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                let staged = try #require(entries.first(where: { $0.lastPathComponent.hasPrefix(".chipmunk-reviewed-export-") }))
                try FileManager.default.removeItem(at: staged)
                try unknown.write(to: staged)
            })
            Issue.record("Unknown staged replacement must not be published")
        } catch let issue as ReviewedPrivateExportIssue {
            guard case .needsInspection(let location) = issue else { Issue.record("Expected preservation/inspection"); return }
            #expect(URL(fileURLWithPath:location).lastPathComponent.hasPrefix(".chipmunk-reviewed-export-"))
        }
        let entries = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let preserved = try #require(entries.first(where: { $0.lastPathComponent.hasPrefix(".chipmunk-reviewed-export-") }))
        #expect(try Data(contentsOf: preserved) == unknown)
        #expect(!FileManager.default.fileExists(atPath: target.path))
        let exact = try ReviewedPrivateExportDestination.prepare(target, bytes: bytes, fileExtension: "json", limit: 128 * 1024)
        let substitute = Data("do not remove substitute".utf8)
        #expect(throws: ReviewedPrivateExportIssue.self) {
            try exact.publish(bytes, afterPublish: {
                try FileManager.default.removeItem(at: target)
                try substitute.write(to: target)
            })
        }
        #expect(try Data(contentsOf: target) == substitute)
        let appended = root.appendingPathComponent("appended.json")
        let appendReview = try ReviewedPrivateExportDestination.prepare(appended, bytes:bytes, fileExtension:"json", limit:128*1024)
        #expect(throws: ReviewedPrivateExportIssue.self) {
            try appendReview.publish(bytes, afterPublish: {
                let handle = try FileHandle(forWritingTo: appended)
                defer { try? handle.close() }
                try handle.seekToEnd(); try handle.write(contentsOf:Data("extra".utf8))
            })
        }
        #expect(try Data(contentsOf: appended) == bytes + Data("extra".utf8))
    }
    @Test func inheritedExtendedACLClearedBeforePublishingAndDuringReadback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let dir = open(root.path, O_RDONLY | O_DIRECTORY)
        try #require(dir >= 0)
        defer { close(dir) }
        let aclText = "!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:allow,file_inherit:read\n"
        let inherited = try #require(acl_from_text(aclText))
        defer { acl_free(UnsafeMutableRawPointer(inherited)) }
        try #require(acl_set_fd_np(dir, inherited, ACL_TYPE_EXTENDED) == 0)
        let probe = openat(dir, "empty-probe", O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW, 0o600)
        try #require(probe >= 0)
        defer { close(probe) }
        let inheritedProbe = try #require(acl_get_fd_np(probe, ACL_TYPE_EXTENDED))
        acl_free(UnsafeMutableRawPointer(inheritedProbe))
        let bytes = try sample().bytes, output = root.appendingPathComponent("private.json")
        let review = try ReviewedPrivateExportDestination.prepare(output, bytes: bytes, fileExtension: "json", limit: 128 * 1024)
        func verifyNoACL(_ fd: Int32) -> Bool {
            errno = 0
            if let present = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) {
                acl_free(UnsafeMutableRawPointer(present)); return false
            }
            return errno == ENOENT
        }
        try review.publish(bytes, beforePublish: {
            let stage = try #require(FileManager.default.contentsOfDirectory(at:root, includingPropertiesForKeys:nil)
                .first { $0.lastPathComponent.hasPrefix(".chipmunk-reviewed-export-") })
            let stagedFD = open(stage.path, O_RDONLY | O_NOFOLLOW)
            try #require(stagedFD >= 0)
            defer { close(stagedFD) }
            #expect(verifyNoACL(stagedFD))
            #expect(try Data(contentsOf: stage) == bytes)
        })
        let file = open(output.path, O_RDONLY | O_NOFOLLOW)
        try #require(file >= 0)
        defer { close(file) }
        #expect(verifyNoACL(file))
        var info = stat(); #expect(fstat(file, &info) == 0 && info.st_uid == geteuid() && info.st_mode & 0o777 == 0o600)
        #expect(try Data(contentsOf:output) == bytes)
    }

}
