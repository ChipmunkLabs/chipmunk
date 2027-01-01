import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct PromptRecipePackTests {
    @Test func exactDataOnlyPackRoundTripFreshIDsAndExclusiveExport() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = PromptTemplate(id: UUID(), name: "Review", body: "🙂 Inspect {{topic}}; no commands.\r\n")
        let other = PromptTemplate(id: UUID(), name: "Test plan", body: "Write tests for {{feature}}.")
        let pack = try PromptRecipePack(templates: [original, other])
        let data = try pack.encoded()
        #expect(try PromptRecipePack.decode(data) == pack)
        #expect(!String(decoding: data, as: UTF8.self).contains(original.id.uuidString))
        let url = folder.appendingPathComponent("review.chipprompt")
        try pack.write(to: url)
        #expect(try PromptRecipePack.read(url) == pack)
        #expect(throws: PromptRecipePack.Issue.destination) { try pack.write(to: url) }
        #expect(try Data(contentsOf: url) == data)
        var changed = data; changed[changed.count - 1] ^= 1
        #expect(throws: PromptRecipePack.Issue.format) { try PromptRecipePack.decode(changed) }
        let imports = try PromptRecipeImportPlan(baseline: [], entries: pack.entries).additions(current: [])
        #expect(imports.map(\.id) != [original.id, other.id] && imports[0].body.utf8.elementsEqual(original.body.utf8))
    }

    @Test func explicitSkillOnlyImportsLiteralExactTextAndRejectsLinkedFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let skill = folder.appendingPathComponent("testing")
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        let file = skill.appendingPathComponent("SKILL.md")
        let literal = "---\nname: review\nallowed-tools: Bash\n---\nRead scripts/check.sh only when manually asked.\n"
        try Data(literal.utf8).write(to: file)
        let pack = try PromptRecipePack.read(file)
        #expect(pack.entries.count == 1 && pack.entries[0].body.utf8.elementsEqual(literal.utf8))
        let alias = folder.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: skill)
        #expect(throws: PromptRecipePack.Issue.format) { try PromptRecipePack.read(alias.appendingPathComponent("SKILL.md")) }
        let linked = folder.appendingPathComponent("SKILL.md")
        try FileManager.default.linkItem(at: file, to: linked)
        #expect(throws: PromptRecipePack.Issue.size) { try PromptRecipePack.read(linked) }
        try FileManager.default.removeItem(at: linked)
        let other = skill.appendingPathComponent("secret.md")
        try Data(literal.utf8).write(to: other)
        #expect(throws: PromptRecipePack.Issue.format) { try PromptRecipePack.read(other) }
    }

    @Test func reviewedImportIsAtomicAndNeverRenamesOrOverwritesExistingPrompts() throws {
        let history = ChatHistory(directory: nil)
        let existing = PromptTemplate(id: UUID(), name: "Review", body: "Original")
        #expect(history.saveTemplate(existing))
        let baseline = history.index.templates
        let duplicate = PromptRecipeImportPlan(baseline: baseline, entries: [.init(name: "review", body: "Replacement"), .init(name: "Other", body: "Other")])
        #expect(throws: PromptRecipePack.Issue.duplicate) { try history.importPromptRecipes(duplicate) }
        #expect(history.index.templates == baseline)
        let valid = PromptRecipeImportPlan(baseline: baseline, entries: [.init(name: "Review copy", body: "Second"), .init(name: "Test", body: "Test {{name}}")])
        let inserted = try history.importPromptRecipes(valid)
        #expect(inserted.count == 2 && history.index.templates.count == 3)
        #expect(history.index.templates.first == existing)
        #expect(throws: PromptRecipePack.Issue.changed) { try history.importPromptRecipes(valid) }
        #expect(history.index.templates.count == 3)
    }
}
