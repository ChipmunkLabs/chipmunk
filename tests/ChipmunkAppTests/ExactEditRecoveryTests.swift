import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ExactEditRecoveryTests {
    @Test func ordinaryMixedToUniformCRLFAndNormalizationChangeRestoresExactOriginal() async throws {
        let project = ScratchProject(), local = await WorkspaceModelFixture(persistWorkspace: true)
        defer { project.cleanup(); local.cleanup() }
        let original = "same\nCafe\u{301}\r\nlast"
        let replacement = "same\r\nCaf\u{e9}\r\nlast\r\n"
        try project.write("a.txt", original)
        let model = local.model, actions = model.projectActions
        model.coding.open(project.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let root = try #require(model.coding.root)
        let initialSnapshot = try #require(model.coding.index?.snapshot)
        let edit = try ProjectEdit(file: root.read("a.txt"), replacement: replacement)
        #expect(Data(edit.replacement.utf8) == Data(replacement.utf8))
        let changed = LineDiff(file: edit.patch.files[0]).unified.filter { $0.line.changed }
        #expect(changed.contains { $0.line.byteDetail == "LF" })
        #expect(changed.contains { $0.line.byteDetail == "CRLF" })
        #expect(changed.contains { $0.line.byteDetail == "No final newline" })
        try actions.request(.edit(edit), root: root, session: nil)
        let id = try #require(actions.pending?.id)
        #expect(await actions.approve(id, model: model))
        #expect(try Data(root.read("a.txt").text.utf8) == Data(replacement.utf8))
        // Applying refreshes the indexed project asynchronously. A new
        // inverse review must be based on the settled current index, never
        // the prior snapshot retained while the reader refresh is in flight.
        for _ in 0..<600 where model.coding.reading || model.coding.index?.snapshot == initialSnapshot {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try #require(!model.coding.reading && model.coding.root == root && model.coding.index?.snapshot != initialSnapshot)
        let record = try #require(actions.batchRecords.first(where: { $0.id == id }))
        let reverse = try #require(record.undoEdits(in: root).first)
        #expect(Data(reverse.replacement.utf8) == Data(original.utf8))
        try actions.request(.edit(reverse), root: root, session: nil, reversingBatchID: id)
        #expect(await actions.approve(try #require(actions.pending?.id), model: model))
        #expect(try Data(root.read("a.txt").text.utf8) == Data(original.utf8))
        #expect(actions.batchRecords.first(where: { $0.id == id })?.state == .undone)
    }

    @Test func ordinaryUniformCRLFPreservationIsDistinctFromExactReverse() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("a.txt", "one\r\ntwo\r\n")
        let root = try ProjectFolderScope(f.url), file = try root.read("a.txt")
        let normal = try ProjectEdit(file: file, replacement: "one\nthree\n")
        #expect(Data(normal.replacement.utf8) == Data("one\r\nthree\r\n".utf8))
        let exact = try ProjectEdit(file: file, exactReplacement: "one\nthree")
        #expect(Data(exact.replacement.utf8) == Data("one\nthree".utf8))
        #expect(try Data(root.replace(exact).text.utf8) == Data("one\nthree".utf8))
    }
}
