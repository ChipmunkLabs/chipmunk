import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct RawExternalPathTests {
    @Test func pathsSplitAtPOSIXSlashBytesEvenBeforeCombiningScalars() throws {
        let url = URL(fileURLWithPath: "/tmp/example/\u{0301}folder/note.txt")
        let path = try #require(RawExternalPath(url))
        #expect(path.parts.map { Data($0.utf8) } == ["private", "tmp", "example", "\u{0301}folder", "note.txt"].map { Data($0.utf8) })
        #expect(path.leaf == "note.txt" && path.parentPath.utf8.elementsEqual("/private/tmp/example/\u{0301}folder".utf8))
        #expect(RawExternalPath.absoluteParts("/tmp/../\u{0301}folder/file") == nil)
        #expect(RawExternalPath.absoluteParts("/tmp/\0hidden/file") == nil)
        #expect(RawExternalPath.exactContains("/Volumes/Café/work", root: "/Volumes/Café"))
        #expect(!RawExternalPath.exactContains("/Volumes/Cafe\u{0301}/work", root: "/Volumes/Café"))
        #expect(!RawExternalPath.exactContains("/Volumes/Share2/work", root: "/Volumes/Share"))
        for value in ["../\u{0301}file.swift", "src/../\u{0301}file.swift", "/\u{0301}absolute.swift", "x\\\u{0301}file", "file.swift:\u{0301}2"] {
            #expect(throws: ProjectProblem.self) { try CodingQuickOpen.Query(value) }
        }
        let valid = try CodingQuickOpen.Query("src/\u{0301}file.swift:2")
        #expect(valid.line == 2 && valid.path.utf8.elementsEqual("src/\u{0301}file.swift".utf8))
        #expect(ConnectedShare.connectionURL("smb://host/ordinary/%2e%2e/%CC%81folder") == nil)
        #expect(ConnectedShare.connectionURL("smb://host/ordinary/../%CC%81folder") == nil)
        #expect(ConnectedShare.connectionURL("smb://host/ordinary/%CC%81folder") != nil)
    }

    @Test func actualExternalReadersRefuseIntermediateSymlinkAndSensitiveDirectoryDespiteCombiningLeaf() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let visibleRoot = parent.appendingPathComponent("ordinary"), alias = parent.appendingPathComponent("linked")
        let folder = visibleRoot.appendingPathComponent("\u{0301}folder", isDirectory: true)
        let hidden = parent.appendingPathComponent(".ssh").appendingPathComponent("\u{0301}folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: visibleRoot)
        let aliasFolder = alias.appendingPathComponent("\u{0301}folder", isDirectory: true)
        let note = "Synthetic attachment fixture only"
        let palette = try ThemePassport(name: "Fixture accent", accent: .init(red: 122, green: 68, blue: 20))
        let prompts = try PromptRecipePack(entries: [.init(name: "Fixture prompt", body: "Synthetic local prompt")])
        for location in [folder, hidden] {
            try note.write(to: location.appendingPathComponent("Note.txt"), atomically: true, encoding: .utf8)
            try palette.encoded().write(to: location.appendingPathComponent("Fixture.chiptheme"))
            try prompts.encoded().write(to: location.appendingPathComponent("Fixture.chipprompt"))
        }
        #expect(try ComposerReference.read(folder.appendingPathComponent("Note.txt")) == note)
        #expect(try ThemePassport.read(folder.appendingPathComponent("Fixture.chiptheme")) == palette)
        #expect(try PromptRecipePack.read(folder.appendingPathComponent("Fixture.chipprompt")) == prompts)
        #expect(throws: ComposerReference.Issue.unsupported) { try ComposerReference.read(aliasFolder.appendingPathComponent("Note.txt")) }
        #expect(throws: ComposerReference.Issue.sensitive) { try ComposerReference.read(hidden.appendingPathComponent("Note.txt")) }
        #expect(throws: ThemePassport.Issue.file) { try ThemePassport.read(aliasFolder.appendingPathComponent("Fixture.chiptheme")) }
        #expect(throws: ThemePassport.Issue.file) { try ThemePassport.read(hidden.appendingPathComponent("Fixture.chiptheme")) }
        #expect(throws: PromptRecipePack.Issue.format) { try PromptRecipePack.read(aliasFolder.appendingPathComponent("Fixture.chipprompt")) }
        #expect(throws: PromptRecipePack.Issue.format) { try PromptRecipePack.read(hidden.appendingPathComponent("Fixture.chipprompt")) }
        let forbidden = hidden.appendingPathComponent("Never-created.chipprompt")
        #expect(throws: PromptRecipePack.Issue.format) { try prompts.write(to: forbidden) }
        #expect(!FileManager.default.fileExists(atPath: forbidden.path))
        let allowed = folder.appendingPathComponent("Owner-copy.chipprompt")
        try prompts.write(to: allowed)
        #expect(try PromptRecipePack.read(allowed) == prompts)
        #expect(try String(contentsOf: hidden.appendingPathComponent("Note.txt"), encoding: .utf8) == note)
    }

    @Test func readerTabLabelsUseRealSlashComponentsWhenNameStartsWithCombiningMark() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("placeholder.txt", "fixture")
        let root = try ProjectFolderScope(f.url)
        let a = ProjectEntry(id: "src/\u{0301}dir/Shared.swift"), b = ProjectEntry(id: "tests/\u{0301}dir/Shared.swift")
        let index = ProjectIndex(root: root, entries: [a, b])
        var tabs = CodingFileTabs(); tabs.reconcile(in: index)
        try tabs.visit(a, location: .init(path: a.id, line: nil, changes: false), in: index)
        try tabs.visit(b, location: .init(path: b.id, line: nil, changes: false), in: index)
        let first = try #require(tabs.item(a.id)), second = try #require(tabs.item(b.id))
        #expect(tabs.label(first).parent?.utf8.elementsEqual("src/\u{0301}dir".utf8) == true)
        #expect(tabs.label(second).parent?.utf8.elementsEqual("tests/\u{0301}dir".utf8) == true)
    }
}
