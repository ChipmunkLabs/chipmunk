import Darwin
import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectNewFilePublicationTests {
    private func plan(_ f: ScratchProject, path: String = "new.txt", text: String = "approved text\n", now: Date = Date()) throws -> (ProjectFolderScope, ProjectNewFilePlan) {
        try f.write("existing.txt", "sentinel original\n")
        if let parent = path.split(separator: "/").dropLast().last {
            let folder = f.url.appendingPathComponent(String(parent))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let root = try ProjectFolderScope(f.url)
        return (root, try ProjectNewFilePlan(root: root, session: "test-session", source: UUID(), path: path, text: text, now: now))
    }

    private func read(_ url: URL) throws -> Data { try Data(contentsOf: url) }

    @Test func publicationIsNotVisibleUntilCompleteExactPrivateUnicodeBytesAreStaged() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let text = "café\r\n" + String(repeating: "source line\n", count: 500) + "no final newline"
        let (root, item) = try plan(f, text: text)
        let destination = f.url.appendingPathComponent("new.txt")
        var stages = 0, synced = false
        let outcome = item.apply(checkpoint: { phase, sibling in
            if case .beforePublish = phase {
                stages += 1
                #expect(!FileManager.default.fileExists(atPath: destination.path))
                let staged = f.url.appendingPathComponent(sibling)
                #expect((try? read(staged)) == Data(text.utf8))
                var metadata = stat()
                #expect(lstat(staged.path, &metadata) == 0 && metadata.st_mode & 0o777 == 0o600)
            }
        }, synchronizeParent: { point, fd in
            if case .published = point { synced = true }
            return fsync(fd) == 0
        })
        guard case .created(let file) = outcome else { Issue.record("\(outcome.message)"); return }
        #expect(stages == 1 && synced)
        #expect(file.text.utf8.elementsEqual(text.utf8) && file.mode & 0o777 == 0o600)
        #expect(try root.read("new.txt").sameVersion(as: file))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.url.path).allSatisfy { !$0.hasPrefix(".chipmunk-new-") })
        #expect(try root.read("existing.txt").text == "sentinel original\n")
    }

    @Test func emptyFilePublicationAndExpiredPlanRemainExact() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let now = Date()
        let (root, item) = try plan(f, text: "", now: now)
        let expired = item.apply(now: now.addingTimeInterval(301))
        guard case .notCreated = expired else { Issue.record("\(expired.message)"); return }
        #expect(!FileManager.default.fileExists(atPath: f.url.appendingPathComponent("new.txt").path))
        let result = item.apply(now: now)
        guard case .created(let file) = result else { Issue.record("\(result.message)"); return }
        #expect(file.text.isEmpty && file.byteCount == 0 && file.mode & 0o777 == 0o600)
        #expect(try root.read("new.txt").sameVersion(as: file))
    }

    @Test func exclusiveRenameNeverOverwritesCompetingRegularFileOrSymbolicLink() throws {
        for link in [false, true] {
            let f = ScratchProject(); defer { f.cleanup() }
            let (_, item) = try plan(f)
            let destination = f.url.appendingPathComponent("new.txt"), sentinel = f.url.appendingPathComponent("existing.txt")
            let outcome = item.apply(checkpoint: { phase, _ in
                if case .beforePublish = phase {
                    if link { try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: sentinel) }
                    else { try Data("other writer\n".utf8).write(to: destination) }
                }
            })
            guard case .notCreated = outcome else { Issue.record("\(outcome.message)"); continue }
            if link { #expect(try FileManager.default.destinationOfSymbolicLink(atPath: destination.path) == sentinel.path) }
            else { #expect(try read(destination) == Data("other writer\n".utf8)) }
            #expect(try read(sentinel) == Data("sentinel original\n".utf8))
            #expect(try FileManager.default.contentsOfDirectory(atPath: f.url.path).allSatisfy { !$0.hasPrefix(".chipmunk-new-") })
        }
    }

    @Test func beforePublicationSiblingSubstitutionAndInPlaceMutationAreNotCleanedOrPublished() throws {
        for substitute in [false, true] {
            let f = ScratchProject(); defer { f.cleanup() }
            let (_, item) = try plan(f)
            var siblingName: String?
            let target = f.url.appendingPathComponent("new.txt"), sentinel = f.url.appendingPathComponent("existing.txt")
            let moved = f.url.appendingPathComponent("preserved-staged.txt")
            let outcome = item.apply(checkpoint: { phase, sibling in
                if case .beforePublish = phase {
                    siblingName = sibling
                    let staged = f.url.appendingPathComponent(sibling)
                    if substitute {
                        try FileManager.default.moveItem(at: staged, to: moved)
                        try FileManager.default.createSymbolicLink(at: staged, withDestinationURL: sentinel)
                    } else { try Data("competing same-inode bytes\n".utf8).write(to: staged) }
                }
            })
            guard case .needsInspection = outcome else { Issue.record("\(outcome.message)"); continue }
            let sibling = f.url.appendingPathComponent(try #require(siblingName))
            #expect(!FileManager.default.fileExists(atPath: target.path))
            if substitute {
                #expect(try FileManager.default.destinationOfSymbolicLink(atPath: sibling.path) == sentinel.path)
                #expect(try read(moved) == Data("approved text\n".utf8))
            } else { #expect(try read(sibling) == Data("competing same-inode bytes\n".utf8)) }
            #expect(try read(sentinel) == Data("sentinel original\n".utf8))
        }
    }

    @Test func movedParentBeforePublicationRetainsOnlyPrivateStageAndNeverWritesFinalPath() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let (root, item) = try plan(f, path: "nested/new.txt")
        let moved = f.url.appendingPathComponent("moved")
        var stagedName: String?
        let outcome = item.apply(checkpoint: { phase, sibling in
            if case .beforePublish = phase {
                stagedName = sibling
                try FileManager.default.moveItem(at: f.url.appendingPathComponent("nested"), to: moved)
                try f.write("nested/new.txt", "unrelated replacement parent\n")
            }
        })
        // The original absolute parent witness no longer matches. Even
        // cleanup of our private staged bytes must not use the moved path.
        guard case .needsInspection = outcome else { Issue.record("\(outcome.message)"); return }
        let sibling = try #require(stagedName)
        #expect(sibling.hasPrefix(".chipmunk-new-"))
        #expect(try root.read("nested/new.txt").text == "unrelated replacement parent\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: moved.path) == [sibling])
        #expect(try read(moved.appendingPathComponent(sibling)) == Data("approved text\n".utf8))
        var metadata = stat()
        #expect(lstat(moved.appendingPathComponent(sibling).path, &metadata) == 0 && metadata.st_mode & 0o777 == 0o600)
        #expect(!FileManager.default.fileExists(atPath: moved.appendingPathComponent("new.txt").path))
    }

    @Test func postPublicationMovedParentOrCompetingLeafMutationIsPreservedAndReported() throws {
        for moveParent in [false, true] {
            let f = ScratchProject(); defer { f.cleanup() }
            let (root, item) = try plan(f, path: "nested/new.txt")
            let moved = f.url.appendingPathComponent("moved")
            let outcome = item.apply(checkpoint: { phase, _ in
                if case .afterPublish = phase {
                    if moveParent {
                        try FileManager.default.moveItem(at: f.url.appendingPathComponent("nested"), to: moved)
                        try f.write("nested/new.txt", "unrelated replacement parent\n")
                    } else { try Data("owner changed published bytes\n".utf8).write(to: f.url.appendingPathComponent("nested/new.txt")) }
                }
            })
            guard case .needsInspection = outcome else { Issue.record("\(outcome.message)"); continue }
            if moveParent {
                #expect(try root.read("nested/new.txt").text == "unrelated replacement parent\n")
                #expect(try read(moved.appendingPathComponent("new.txt")) == Data("approved text\n".utf8))
            } else {
                #expect(try root.read("nested/new.txt").text == "owner changed published bytes\n")
            }
        }
    }

    @Test func postPublicationLeafSubstitutionAndUncertainDirectorySyncNeverDeleteAnything() throws {
        let f = ScratchProject(), g = ScratchProject(); defer { f.cleanup(); g.cleanup() }
        let (_, item) = try plan(f)
        let destination = f.url.appendingPathComponent("new.txt"), moved = f.url.appendingPathComponent("preserved-published.txt")
        let sentinel = f.url.appendingPathComponent("existing.txt")
        let changed = item.apply(checkpoint: { phase, _ in
            if case .afterPublish = phase {
                try FileManager.default.moveItem(at: destination, to: moved)
                try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: sentinel)
            }
        })
        guard case .needsInspection = changed else { Issue.record("\(changed.message)"); return }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: destination.path) == sentinel.path)
        #expect(try read(moved) == Data("approved text\n".utf8))
        #expect(try read(sentinel) == Data("sentinel original\n".utf8))

        let (second, pending) = try plan(g)
        let uncertain = pending.apply(synchronizeParent: { point, fd in
            if case .published = point { return false }
            return fsync(fd) == 0
        })
        guard case .needsInspection = uncertain else { Issue.record("\(uncertain.message)"); return }
        #expect(uncertain.message.contains("parent-directory durability"))
        #expect(try second.read("new.txt").text == "approved text\n")
    }

    @Test func cleanupDurabilityFailureAfterExclusiveRefusalIsNotCalledSafeNoCreate() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let (_, item) = try plan(f)
        let destination = f.url.appendingPathComponent("new.txt")
        let outcome = item.apply(checkpoint: { phase, _ in
            if case .beforePublish = phase { try Data("other writer\n".utf8).write(to: destination) }
        }, synchronizeParent: { point, fd in
            if case .cleanedUp = point { return false }
            return fsync(fd) == 0
        })
        guard case .needsInspection = outcome else { Issue.record("\(outcome.message)"); return }
        #expect(outcome.message.contains("No approved final path was published"))
        #expect(try read(destination) == Data("other writer\n".utf8))
    }
}
