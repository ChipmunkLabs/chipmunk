import Foundation
import Darwin
import Testing
@testable import ChipmunkApp

struct ProjectStableReadTests {
    @Test func stableReadRejectsSameSizeInPlaceMutationBeforeReturningPreview() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("source.txt", "alpha")
        let root = try ProjectFolderScope(f.url)
        let initial = try root.read("source.txt")
        #expect(throws: ProjectProblem.self) {
            try root.withParent("source.txt") { parent, leaf in
                try root.read(parent: parent, name: leaf, path: "source.txt") {
                    let fd = openat(parent, leaf, O_WRONLY | O_NOFOLLOW | O_CLOEXEC)
                    guard fd >= 0 else { throw ProjectProblem("fixture open failed") }
                    defer { close(fd) }
                    let bytes = Data("bravo".utf8)
                    let count = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
                    guard count == 5, fsync(fd) == 0 else { throw ProjectProblem("fixture write failed") }
                }
            }
        }
        #expect(try root.read("source.txt").text == "bravo")
        #expect(try root.read("source.txt").inode == initial.inode)
    }
    @Test func stableReadRejectsReplacedPathEvenIfOldDescriptorStillHasExactBytes() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("source.txt", "exact")
        let root = try ProjectFolderScope(f.url)
        #expect(throws: ProjectProblem.self) {
            try root.withParent("source.txt") { parent, leaf in
                try root.read(parent: parent, name: leaf, path: "source.txt") {
                    try Data("exact".utf8).write(to: f.url.appendingPathComponent("replacement.txt"))
                    guard renameat(parent, "replacement.txt", parent, leaf) == 0 else { throw ProjectProblem("fixture replace failed") }
                }
            }
        }
        #expect(try root.read("source.txt").text == "exact")
    }
}
