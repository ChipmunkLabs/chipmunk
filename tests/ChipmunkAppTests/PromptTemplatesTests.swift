import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct PromptTemplatesTests {
    private func item(_ body: String = "Review {{topic}} for {{audience}}. Topic: {{topic}}.", name: String = "Review") -> PromptTemplate {
        PromptTemplate(id: UUID(), name: name, body: body)
    }

    @Test func literalFillWithRepeatedFieldsAndUnicodePreservesDraft() throws {
        let prompt = item("📚 Review {{topic}} for {{audience}}. Topic: {{topic}}. Literal {x}.")
        #expect(prompt.valid && prompt.variables == ["topic", "audience"])
        let values = ["topic": "{{audience}} /schedule 🐿️", "audience": "한국어 learners"]
        let result = try prompt.render(values: values)
        #expect(result == "📚 Review {{audience}} /schedule 🐿️ for 한국어 learners. Topic: {{audience}} /schedule 🐿️. Literal {x}.")
        #expect(try prompt.inserting(values: values, into: "Existing draft ✨") == "Existing draft ✨\n\n" + result)
        #expect(throws: PromptTemplate.Issue.missing) { try prompt.render(values: ["topic": ""]) }
        #expect(throws: PromptTemplate.Issue.missing) { try prompt.render(values: ["topic": "x", "audience": "y", "unrequested": "z"]) }
        #expect(throws: PromptTemplate.Issue.command) { try item("/schedule tomorrow").inserting(values: [:], into: "") }
        #expect(try item("Explain code").inserting(values: [:], into: "") == "Explain code")
    }

    @Test func validatesMetadataAndBoundsBeforePublishing() throws {
        #expect(!item(" ", name: "Empty").valid)
        #expect(!item("x", name: "Oops\nHeader").valid)
        #expect(!item(String(repeating: "🎉", count: PromptTemplate.maxBodyBytes / 4 + 1)).valid)
        #expect(!item((0...PromptTemplate.maxVariables).map { "{{field\($0)}}" }.joined()).valid)
        let repeated = item(String(repeating: "{{topic}}", count: 9))
        #expect(repeated.valid)
        #expect(throws: PromptTemplate.Issue.tooLarge) {
            try repeated.render(values: ["topic": String(repeating: "a", count: PromptTemplate.maxValueBytes)])
        }
        #expect(throws: PromptTemplate.Issue.tooLarge) {
            try repeated.render(values: ["topic": String(repeating: "a", count: PromptTemplate.maxValueBytes + 1)])
        }
        var index = ChatIndex()
        let one = item()
        let created = index.saveTemplate(one, replacing: nil)
        #expect(created)
        let duplicateName = index.saveTemplate(item("other", name: "review"), replacing: nil)
        #expect(!duplicateName)
        let duplicateID = index.saveTemplate(one, replacing: nil)
        #expect(!duplicateID)
        var two = one
        two.body = "Updated"
        let updated = index.saveTemplate(two, replacing: one)
        #expect(updated)
        let staleUpdate = index.saveTemplate(one, replacing: one)
        #expect(!staleUpdate)
        let staleDelete = index.removeTemplate(one)
        #expect(!staleDelete)
        let deleted = index.removeTemplate(two)
        #expect(deleted && index.templates.isEmpty)
    }

    @Test func localPersistenceIncludesPendingDraftAndRefusesCorruptArchive() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = ChatHistory(directory: folder)
        history.setDraft("unsent text", for: "chat-1")
        let original = item()
        #expect(history.saveTemplate(original))
        let reopened = ChatHistory(directory: folder)
        #expect(reopened.index.templates == [original])
        #expect(reopened.index.drafts["chat-1"] == "unsent text")
        let path = folder.appendingPathComponent("chats.json")
        var raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any])
        let list = try #require(raw["templates"] as? [[String: Any]])
        raw["templates"] = list + list
        let malformed = try JSONSerialization.data(withJSONObject: raw)
        try malformed.write(to: path)
        let failed = ChatHistory(directory: folder)
        #expect(failed.loadFailed && !failed.saveTemplate(item("next", name: "Next")))
        #expect(try Data(contentsOf: path) == malformed)
    }

    @Test func failedSaveLeavesPreviousInMemoryTemplatesAndLegacyBackupsMigrate() throws {
        let legacy = Data(#"{"version":1,"pins":[],"archived":[],"drafts":{},"scratch":""}"#.utf8)
        var migrated = try JSONDecoder().decode(ChatIndex.self, from: legacy)
        #expect(migrated.valid && migrated.templates.isEmpty)
        let prompt = item()
        let created = migrated.saveTemplate(prompt, replacing: nil)
        #expect(created)
        let backupEncoding = try PropertyListEncoder().encode(migrated)
        #expect(try PropertyListDecoder().decode(ChatIndex.self, from: backupEncoding) == migrated)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = ChatHistory(directory: folder)
        #expect(history.saveTemplate(prompt))
        let path = folder.appendingPathComponent("chats.json")
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        var edited = prompt
        edited.body = "Edit"
        #expect(!history.saveTemplate(edited, replacing: prompt))
        #expect(history.index.templates == [prompt] && history.issue != nil)
        #expect(!history.removeTemplate(prompt))
        #expect(history.index.templates == [prompt])
    }
}
