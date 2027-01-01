import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectReachableReadTests {
    @Test func movedParentCannotReturnOldExactPreviewEvenWithSameBytesAtNewPath() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("nested/source.txt", "old exact")
        let root = try ProjectFolderScope(f.url)
        let old = try root.read("nested/source.txt")
        #expect(throws: ProjectProblem.self) {
            try root.read("nested/source.txt", afterPreview: {
                let moved = f.parent.appendingPathComponent("moved-outside-project")
                try FileManager.default.moveItem(at: f.url.appendingPathComponent("nested"), to: moved)
                try f.write("nested/source.txt", "old exact")
            })
        }
        let current = try root.read("nested/source.txt")
        #expect(current.text == old.text && current.inode != old.inode)
    }
}
