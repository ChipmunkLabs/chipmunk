import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ArtifactStructuredDataTests {
    @Test func checklistIgnoresFencesAndChangesOnlyExactMarkerWithCRLF() throws {
        let original = "Heading 🐿️\r\n- [ ] Same\r\n- [X] Same\r\n```md\r\n- [ ] Not a task\r\n```\r\n  * [ ] Nested\n+ [ ]"
        let tasks = ArtifactChecklist.rows(in: original).compactMap(\.task)
        #expect(tasks.map(\.title) == ["Same", "Same", "Nested", ""])
        #expect(tasks.map(\.checked) == [false, true, false, false])
        let changed = try ArtifactChecklist.setting(tasks[0], checked: true, in: original)
        let expected = original.replacingOccurrences(of: "- [ ] Same", with: "- [x] Same")
        #expect(Data(changed.utf8) == Data(expected.utf8))
        #expect(throws: (any Error).self) { try ArtifactChecklist.setting(tasks[0], checked: false, in: changed) }
    }

    @Test func tableScopeRejectsFencedMalformedAndStaleTablesWithoutRewritingOtherBytes() throws {
        let body = "Intro 🐿️\r\n| Name | Data |\r\n| :--- | ---: |\r\n| One | a\\|b |\r\nAfter\r\n```md\r\n| Not | Table |\r\n| --- | --- |\r\n```\r\n\r\n| Broken | Row |\r\n| --- | --- |\r\n| Missing |\r\n"
        let item = Artifact(id: UUID(), title: "Test", body: body, kind: .document, language: "")
        let tables = ArtifactTableSnapshot.tables(in: item)
        #expect(tables.count == 1)
        let table = try #require(tables.first)
        #expect(table.grid.rows == [["One", "a\\|b"]])
        #expect(table.grid.alignments == [.left, .right])
        #expect(try table.replacing(in: item, edited: table.grid) == body)
        var grid = table.grid
        grid.rows[0][1] = "new | value"
        let changed = try table.replacing(in: item, edited: grid)
        let expected = body.replacingOccurrences(of: "| One | a\\|b |", with: "| One | new \\| value |")
        #expect(Data(changed.utf8) == Data(expected.utf8))
        var stale = item
        stale.markEdited()
        #expect(throws: ArtifactTableGrid.Issue.stale) { try table.replacing(in: stale, edited: grid) }
    }

    @Test func csvParsesQuotedFieldsAndNeutralizesFormulaLookingExportValues() throws {
        let csv = "\u{FEFF}Name,Value\r\n\"a,b\",\"=SUM(1,2)\"\r\n\"He said \"\"hi\"\"\",＋1\r\n"
        let grid = try ArtifactTableGrid.csv(csv)
        #expect(grid.header == ["Name", "Value"])
        #expect(grid.rows == [["a,b", "=SUM(1,2)"], ["He said \"hi\"", "＋1"]])
        let exported = try grid.spreadsheetCSV()
        #expect(exported.contains("\"'=SUM(1,2)\"") && exported.contains("\"'＋1\""))
        #expect(exported.contains("\"He said \"\"hi\"\"\""))
        #expect(grid.rows[0][1] == "=SUM(1,2)")
        #expect(throws: (any Error).self) { try ArtifactTableGrid.csv("A,B\n\"multi\nline\",x") }
        #expect(throws: (any Error).self) { try ArtifactTableGrid.csv("A,B\nwrong") }
        #expect(throws: (any Error).self) { try ArtifactTableGrid.csv("A,B\n\"unclosed,x") }
        let rows = "A\n" + Array(repeating: "row", count: 201).joined(separator: "\n")
        #expect(throws: (any Error).self) { try ArtifactTableGrid.csv(rows) }
    }

    @Test func structuredEditsRetainHistorySourcesAndRejectFailedOrStaleChanges() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = ArtifactLibrary(directory: folder)
        let note = MemoSource(title: "Evidence", text: "Facts")
        let id = try #require(library.create(title: "Checklist", body: "- [ ] Task", kind: .checklist, sources: [note]))
        let original = try #require(library.selected)
        let task = try #require(ArtifactChecklist.rows(in: original.body).first?.task)
        try library.setChecklistTask(task, checked: true, original: original)
        #expect(library.selected?.body == "- [x] Task")
        #expect(throws: (any Error).self) { try library.setChecklistTask(task, checked: false, original: original) }
        let checked = try #require(library.selected)
        try library.applyTable(.blank, snapshot: nil, original: checked)
        let withTable = try #require(library.selected)
        #expect(withTable.body.hasPrefix("- [x] Task\n\n| Column 1 |"))
        #expect(withTable.sources == [note])
        #expect(withTable.revisions.map(\.label) == ["Created", "Checklist update", "Table edit"])
        let table = try #require(ArtifactTableSnapshot.tables(in: withTable).first)
        var grid = table.grid
        grid.rows[0][0] = "New"
        let path = folder.appendingPathComponent("artifacts.json")
        let bytes = try Data(contentsOf: path)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try library.applyTable(grid, snapshot: table, original: withTable) }
        #expect(library.selected == withTable)
        try FileManager.default.removeItem(at: path)
        try bytes.write(to: path)
        try library.applyTable(grid, snapshot: table, original: withTable)
        let reopened = ArtifactLibrary(directory: folder)
        reopened.select(id)
        #expect(reopened.selected?.body.contains("| New |") == true)
        #expect(reopened.selected?.sources == [note])
    }
}
