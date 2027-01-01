import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectEditorLeaseTests {
    @Test func draftCannotBeRetargetedOrReplacedByAnUnrelatedRequest() throws {
        let first = ScratchProject(), second = ScratchProject()
        defer { first.cleanup(); second.cleanup() }
        try first.write("one.swift", "let before = 1\n")
        try first.write("two.swift", "let before = 1\n")
        try second.write("one.swift", "let before = 1\n")
        let root = try ProjectFolderScope(first.url), otherRoot = try ProjectFolderScope(second.url)
        let source = try root.read("one.swift"), other = try root.read("two.swift"), sameNameOtherRoot = try otherRoot.read("one.swift")
        let actions = ProjectActions()
        #expect(actions.beginEditing(source, root: root, session: "chat-a"))
        actions.editorText = "let before = 2\n"
        let edit = try ProjectEdit(file: source, replacement: actions.editorText)
        #expect(actions.editorMatches(source, root: root, session: "chat-a"))
        #expect(!actions.editorMatches(other, root: root, session: "chat-a"))
        #expect(throws: ProjectProblem.self) {
            try actions.request(.edit(ProjectEdit(file: other, replacement: actions.editorText)), root: root, session: "chat-a")
        }
        #expect(throws: ProjectProblem.self) {
            try actions.request(.edit(ProjectEdit(file: sameNameOtherRoot, replacement: actions.editorText)), root: otherRoot, session: "chat-a")
        }
        #expect(throws: ProjectProblem.self) {
            try actions.request(.edit(edit), root: root, session: "chat-b")
        }
        #expect(throws: ProjectProblem.self) {
            try actions.request(.edit(ProjectEdit(file: source, replacement: "let injected = 88\n")), root: root, session: "chat-a")
        }
        #expect(throws: ProjectProblem.self) {
            try actions.request(.check(ProjectProcess(executable: "/usr/bin/true", arguments: [], directory: first.url)), root: root, session: "chat-a")
        }
        #expect(actions.pending == nil && actions.events.isEmpty && actions.showingEditor)
        #expect(actions.editorText == "let before = 2\n" && actions.editorLease?.file.sameVersion(as: source) == true)
        try actions.request(.edit(edit), root: root, session: "chat-a")
        #expect(actions.pending?.name == source.id && actions.editorLease == nil && !actions.showingEditor)
        #expect(try root.read(source.id).sameVersion(as: source))
        actions.discard()
        #expect(actions.pending == nil && actions.editorText.isEmpty && actions.editorLease == nil)
    }

    @Test func samePathExternalChangePreservesDraftButRefusesPreviewAndFreshLease() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("source.swift", "let original = 1\n")
        let root = try ProjectFolderScope(f.url), file = try root.read("source.swift")
        let actions = ProjectActions()
        #expect(actions.beginEditing(file, root: root, session: nil))
        actions.editorText = "let original = 2\n"
        try f.write(file.id, "let external = 3\n")
        #expect(throws: ProjectProblem.self) {
            try actions.request(.edit(ProjectEdit(file: file, replacement: actions.editorText)), root: root, session: nil)
        }
        #expect(actions.pending == nil && actions.showingEditor && actions.editorText == "let original = 2\n" && actions.editorStaleReason != nil)
        #expect(try root.read(file.id).text == "let external = 3\n")
        actions.discard()
        #expect(!actions.beginEditing(file, root: root, session: nil))
        #expect(actions.editorLease == nil && actions.issue != nil)
        let fresh = try root.read(file.id)
        #expect(actions.beginEditing(fresh, root: root, session: nil))
        #expect(actions.editorText == fresh.text)
    }

    @Test func exactDraftComparisonRespectsUniformCRLFNormalization() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("source.py", "value = 1\r\nnext = 2\r\n")
        let root = try ProjectFolderScope(f.url), file = try root.read("source.py")
        let actions = ProjectActions()
        #expect(actions.beginEditing(file, root: root, session: "chat"))
        actions.editorText = "value = 3\nnext = 2\n"
        let edit = try ProjectEdit(file: file, replacement: actions.editorText)
        #expect(edit.replacement.utf8.elementsEqual("value = 3\r\nnext = 2\r\n".utf8))
        try actions.request(.edit(edit), root: root, session: "chat")
        #expect(actions.pending != nil)
        #expect(try root.read(file.id).sameVersion(as: file))
    }

    @Test func staleSourceBeforeAndImmediatelyAfterSuggestNeverReachesFixtureProvider() async throws {
        let local = ScratchProject(), fixture = await WorkspaceModelFixture()
        defer { local.cleanup(); fixture.cleanup() }
        let model = fixture.model, work = model.coding, actions = model.projectActions
        try local.write("source.swift", "let original = 1\n")
        await model.newSession()
        model.selectedModel = try #require(model.models.first).name
        work.open(local.url)
        try await wait { !work.reading && work.index != nil }
        let index = try #require(work.index)
        work.select(try #require(index.entries.first))
        try await wait { !work.reading && work.file != nil }
        let root = try #require(work.root), source = try #require(work.file)
        let before = model.usage.snapshot().day.requests
        #expect(actions.beginEditing(source, root: root, session: model.current?.id))
        actions.instruction = "Update the original"
        try local.write(source.id, "let external = 2\n")
        await #expect(throws: ProjectProblem.self) { _ = try await actions.prepareSuggestion(source, model: model) }
        try await fixture.finish()
        #expect(!model.isGenerating && !actions.editing && actions.pending == nil && actions.issue != nil)
        #expect(model.usage.snapshot().day.requests == before)
        actions.discard()
        work.select(try #require(index.entries.first))
        try await wait { !work.reading && work.file?.text == "let external = 2\n" }
        let current = try #require(work.file)
        #expect(actions.beginEditing(current, root: root, session: model.current?.id))
        actions.instruction = "Change the value"
        let currentReview = try await actions.prepareSuggestion(current, model: model)
        actions.suggest(currentReview, model: model)
        // Same MainActor turn, before runWorkspaceTask's asynchronous
        // provider entry. The second source revalidation must catch it.
        try local.write(current.id, "let raced = 3\n")
        try await fixture.finish()
        #expect(actions.pending == nil && !actions.editing && actions.issue != nil)
        #expect(model.usage.snapshot().day.requests == before)
        #expect(try root.read(current.id).text == "let raced = 3\n")
        actions.discard()
        work.select(try #require(index.entries.first))
        try await wait { !work.reading && work.file?.text == "let raced = 3\n" }
        let fresh = try #require(work.file)
        #expect(actions.beginEditing(fresh, root: root, session: model.current?.id))
        actions.instruction = "Replace with a small fixture result"
        let freshReview = try await actions.prepareSuggestion(fresh, model: model)
        actions.suggest(freshReview, model: model)
        try await fixture.finish()
        #expect(actions.pending?.name == fresh.id && actions.pending?.requiredEndpoint == model.endpoint)
        #expect(model.usage.snapshot().day.requests == before + 1)
        #expect(try root.read(fresh.id).sameVersion(as: fresh))
        actions.discard()
    }
    private func wait(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try #require(condition(), "Working copy fixture did not settle", sourceLocation: sourceLocation)
    }
}
