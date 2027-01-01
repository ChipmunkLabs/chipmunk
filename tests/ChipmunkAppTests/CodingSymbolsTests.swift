import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingSymbolsTests {
    @Test func recognizesDeclarationsAcrossLanguagesAndIgnoresCommentAndLiteralBodies() throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        try fixture.write("source.swift", #"""
            // struct Pretend {}
            /*
            func hidden() {}
            */
            public struct Real {
                func launch() {}
                init() {}
            }
            let sample = """
            func notSource() {}
            """
            """#)
        try fixture.write("source.py", """
            # def ignored():
            class Runner:
                async def execute(self):
                    pass
            '''documentation
            def fake():
            '''
            """)
        try fixture.write("source.ts", """
            export interface State {}
            export async function run() {}
            const handler = () => true
            /* class Fake {} */
            """)
        try fixture.write("Source.java", """
            public class Source {
              public int compute(int n) {
                return helper(n);
              }
            }
            """)
        try fixture.write("source.rs", #"""
            pub struct Item {}
            impl Item {
                pub fn calculate(&self) {}
            }
            let raw = r#"
            fn fake() {}
            "#;
            """#)
        try fixture.write("source.go", """
            type Item struct {}
            func (s Item) Compute(n int) int { return n }
            // func Fake() {}
            """)
        let root = try ProjectFolderScope(fixture.url)
        func names(_ path: String) throws -> [String] {
            CodingSymbols.outline(try root.read(path)).symbols.map(\.name)
        }
        #expect(try names("source.swift") == ["Real", "launch", "init", "sample"])
        #expect(try names("source.py") == ["Runner", "execute"])
        #expect(try names("source.ts") == ["State", "run", "handler"])
        #expect(try names("Source.java") == ["Source", "compute"])
        #expect(try names("source.rs") == ["Item", "Item", "calculate"])
        #expect(try names("source.go") == ["Item", "Compute"])
        let swift = CodingSymbols.outline(try root.read("source.swift"))
        #expect(swift.symbols.first?.line == 5)
        #expect(swift.symbols.first?.kind == .type)
        #expect(swift.symbols[1].kind == .function)
    }

    @Test func searchKeepsMultipleLineHitsAndChangedOnlyScopeAndBounds() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        try fixture.write("a.py", "def needle():\n    return 'needle'\n")
        try fixture.write("b.swift", "func needle() {}\n")
        try fixture.write(".env", "needle\n")
        try FileManager.default.createSymbolicLink(atPath: fixture.url.appendingPathComponent("link.py").path,
                                                  withDestinationPath: "a.py")
        let root = try ProjectFolderScope(fixture.url)
        let entries = [ProjectEntry(id: "a.py", change: .modified), ProjectEntry(id: "b.swift"),
                       ProjectEntry(id: ".env"), ProjectEntry(id: "link.py")]
        let index = ProjectIndex(root: root, entries: entries)
        let found = try await ProjectNavigationSearch.search("needle", mode: .text, changedOnly: false, index: index)
        #expect(found.hits.map { $0.entry.id } == ["a.py", "a.py", "b.swift"])
        #expect(found.hits.map(\.line) == [1, 2, 1])
        #expect(found.partial)
        let symbols = try await ProjectNavigationSearch.search("needle", mode: .symbols, changedOnly: true, index: index)
        #expect(symbols.hits.map(\.title) == ["needle"])
        #expect(symbols.hits.first?.entry.id == "a.py")
        let hit = try #require(found.hits.first)
        #expect(ProjectNavigationSearch.permitted(hit, in: found, current: index))
        let refreshed = ProjectIndex(root: root, entries: entries)
        #expect(!ProjectNavigationSearch.permitted(hit, in: found, current: refreshed))
        try fixture.write("many.py", Array(repeating: "needle", count: 90).joined(separator: "\n"))
        let many = ProjectIndex(root: root, entries: [ProjectEntry(id: "many.py")])
        let capped = try await ProjectNavigationSearch.search("needle", mode: .text, changedOnly: false, index: many)
        #expect(capped.hits.count == ProjectNavigationSearch.maxPerFile && capped.partial)
    }

    @Test func actualCodeNavigationRejectsStaleFileAndJumpsOnFreshVersion() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        try fixture.write("source.py", "def jump():\n    pass\n")
        let work = CodingWorkspace()
        work.open(fixture.url)
        for _ in 0..<200 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index)
        let found = try await ProjectNavigationSearch.search("jump", mode: .symbols, changedOnly: false, index: index)
        let hit = try #require(found.hits.first)
        try fixture.write("source.py", "# new line\ndef jump():\n    pass\n")
        try work.openNavigationResult(hit, results: found)
        for _ in 0..<200 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(work.file == nil)
        #expect(work.issue?.contains("older file version") == true)
        let fresh = try await ProjectNavigationSearch.search("jump", mode: .symbols, changedOnly: false, index: index)
        try work.openNavigationResult(try #require(fresh.hits.first), results: fresh)
        for _ in 0..<200 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(work.file?.id == "source.py" && work.line == 2)
        let file = try #require(work.file)
        let symbol = try #require(CodingSymbols.outline(file).symbols.first)
        try work.openOutlineLocation(symbol, file: file, indexID: index.snapshot)
        for _ in 0..<200 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(work.line == 2 && work.issue == nil)
    }
}
