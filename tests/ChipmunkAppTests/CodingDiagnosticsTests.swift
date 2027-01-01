import Foundation
import Testing
@testable import ChipmunkApp

struct CodingDiagnosticsTests {
    private let root = "/tmp/Example Project"
    private let entries = ["Sources/My File.swift", "Sources/Unique.swift", "src/index.ts", "scripts/test.py",
                           "src/main/java/Example.java", "first/Repeated.swift", "second/Repeated.swift"].map { ProjectEntry(id: $0) }

    @Test func recognizesCommonCompilerAndTracebackLocations() {
        let output = """
        /tmp/Example Project/Sources/My File.swift:10:4: error: Cannot find value
        src/index.ts(3, 7): error TS2304: Cannot find name 'foo'.
        src/index.ts:5:2 - warning TS1234: Suspicious expression
          File "/tmp/Example Project/scripts/test.py", line 19, in main
        src/main/java/Example.java:12: error: cannot find symbol
        Unique.swift:9:1: note: Previous declaration
        """
        let report = CodingDiagnostics.parse(output, rootPath: root, entries: entries)
        #expect(report.rawOutput == output)
        #expect(report.diagnostics.map(\.entryID) == ["Sources/My File.swift", "src/index.ts", "src/index.ts", "scripts/test.py", "src/main/java/Example.java", "Sources/Unique.swift"])
        #expect(report.diagnostics.map(\.line) == [10, 3, 5, 19, 12, 9])
        #expect(report.diagnostics.map(\.column) == [4, 7, 2, nil, nil, 1])
        #expect(report.errors == 3 && report.warnings == 1 && report.unresolved == 0)
        #expect(report.diagnostics[1].message == "TS2304: Cannot find name 'foo'.")
    }

    @Test func mavenJavaDiagnosticsRemainInsideReviewedIndex() {
        let output = "[ERROR] /tmp/Example Project/src/main/java/Example.java:[12,8] cannot find symbol\n[WARNING] src/main/java/Example.java:[3,1] deprecated API\n[ERROR] /tmp/outside/Example.java:[4,2] unrelated"
        let report = CodingDiagnostics.parse(output, rootPath: root, entries: entries)
        #expect(report.diagnostics.map(\.entryID) == ["src/main/java/Example.java", "src/main/java/Example.java", nil])
        #expect(report.diagnostics.map(\.line) == [12, 3, 4])
        #expect(report.diagnostics.map(\.column) == [8, 1, 2])
        #expect(report.errors == 2 && report.warnings == 1)
    }

    @Test func pythonTestFailuresAndLintDiagnostics() {
        let output = "scripts/test.py:12: AssertionError: expected value\nscripts/test.py:6:2: F821 undefined name\nscripts/test.py:7:2: W291 trailing whitespace"
        let report = CodingDiagnostics.parse(output, rootPath: root, entries: entries)
        #expect(report.diagnostics.map(\.line) == [12, 6, 7])
        #expect(report.diagnostics.map(\.column) == [nil, 2, 2])
        #expect(report.diagnostics.allSatisfy { $0.entryID == "scripts/test.py" })
        #expect(report.errors == 2 && report.warnings == 1)
    }

    @Test func rejectsTraversalExternalMissingAndAmbiguousPaths() {
        let output = """
        ../Sources/My File.swift:10:4: error: Out of project
        /tmp/Example Project-other/Sources/Unique.swift:2:1: error: Prefix collision
        /tmp/Example Project/Sources/../Sources/Unique.swift:2:1: error: Traversal
        Repeated.swift:10:3: warning: Ambiguous basename
        elsewhere/Unique.swift:2:1: error: Not an exact relative path
        file:///tmp/Example Project/Sources/Unique.swift:1:1: error: URL not a path
        Deleted.swift:3:1: error: Missing
        ./Sources/Unique.swift:4:1: warning: Exact relative path
        """
        let report = CodingDiagnostics.parse(output, rootPath: root, entries: entries + [ProjectEntry(id: "Deleted.swift", missing: true)])
        #expect(report.diagnostics.count == 8)
        #expect(report.diagnostics.prefix(7).allSatisfy { $0.entryID == nil })
        #expect(report.diagnostics.last?.entryID == "Sources/Unique.swift")
        #expect(report.unresolved == 7)
        #expect(report.rawOutput == output)
    }

    @Test func rawSlashBeforeLeadingCombiningMarkStillMapsOnlyExactDiagnosticPath() {
        let path = "src/\u{0301}folder/File.swift", rootFile = "\u{0301}Root.swift", root = "/tmp/example"
        let entries = [ProjectEntry(id: path), ProjectEntry(id: rootFile)]
        let output = ["\(root)/\(path):1: error: exact absolute", "./\(rootFile):2: error: exact dot-relative",
                      "\(path):3: error: exact relative", "src/../\u{0301}Root.swift:4: error: no traversal"].joined(separator: "\n")
        let report = CodingDiagnostics.parse(output, rootPath: root, entries: entries)
        #expect(report.diagnostics.count == 4)
        #expect(CodingExactPath.same(report.diagnostics[0].entryID, path))
        #expect(CodingExactPath.same(report.diagnostics[1].entryID, rootFile))
        #expect(CodingExactPath.same(report.diagnostics[2].entryID, path))
        #expect(report.diagnostics[3].entryID == nil)
    }

    @Test func canonicalAliasPathsAndAbsoluteRootSpellingNeverBecomeIndexedLocations() throws {
        let composed = "Sources/Café.swift", alias = "Sources/Cafe\u{301}.swift"
        let root = "/tmp/Projéct", aliasRoot = "/tmp/Proje\u{301}ct"
        #expect(composed == alias && root == aliasRoot)
        let output = [
            "\(alias):1: error: alias path", "Cafe\u{301}.swift:1: error: alias basename",
            "\(aliasRoot)/\(composed):1: error: alias root",
            "\(root)/\(composed):1: error: exact root and path",
            "Café.swift:1: error: exact basename"
        ].joined(separator: "\n")
        let report = CodingDiagnostics.parse(output, rootPath: root, entries: [ProjectEntry(id: composed)])
        #expect(report.diagnostics.count == 5 && report.unresolved == 3)
        #expect(report.diagnostics.prefix(3).allSatisfy { $0.entryID == nil })
        #expect(report.diagnostics.suffix(2).allSatisfy { CodingExactPath.same($0.entryID, composed) })
        let two = CodingDiagnostics.parse("\(composed):1: error: identical\n\(alias):1: error: identical", rootPath: root,
            entries: [ProjectEntry(id: composed), ProjectEntry(id: alias)])
        #expect(two.unresolved == 0 && two.grouped.count == 2)
        #expect(two.grouped[0].diagnostic != two.grouped[1].diagnostic)
    }

    @Test func coloredOutputAndInvalidCoordinatesRemainBounded() {
        let output = "\u{1B}[31mSources/Unique.swift:6:2: error: broken\u{1B}[0m\nSources/Unique.swift:0:1: error: invalid\nSources/Unique.swift:6:0: error: invalid column\nSources/Unique.swift:999999999999999999999:1: error: overflow\n" + String(repeating: "x", count: 9000)
        let report = CodingDiagnostics.parse(output, rootPath: root, entries: entries)
        #expect(report.diagnostics.count == 1)
        #expect(report.diagnostics.first?.entryID == "Sources/Unique.swift")
        #expect(report.truncated)
        #expect(report.rawOutput == output)
    }

    @Test func displayedDiagnosticCapKeepsCompleteRawOutput() {
        let output = Array(repeating: "Sources/Unique.swift:1:2: warning: repeated", count: 1001).joined(separator: "\n")
        let report = CodingDiagnostics.parse(output, rootPath: root, entries: entries)
        #expect(report.diagnostics.count == 1000)
        #expect(report.truncated)
        #expect(report.rawOutput == output)
    }

    @Test func neverGuessesCaseOrDuplicateRootBasename() {
        let output = "Repeated.swift:1:2: error: ambiguous\nsources/Unique.swift:2:3: error: case mismatch\nSources/Unique.swift:3:4: error: exact"
        let report = CodingDiagnostics.parse(output, rootPath: root, entries: entries + [ProjectEntry(id: "Repeated.swift")])
        #expect(report.diagnostics.map(\.entryID) == [nil, nil, "Sources/Unique.swift"])
    }

    @Test func rustMultilineErrorsRequireAdjacentPrimarySpanAndBoundContext() {
        let output = """
        error[E0308]: mismatched types
         --> src/main.rs:8:9
          |
        8 |    value
          |    ^^^^^
          = note: expected integer
          = help: change the value
          = help: extra 1
          = help: extra 2
          = help: extra 3

        error: stale header
        unrelated log
         --> src/main.rs:20:1
        warning: unused variable
         --> /tmp/outside/main.rs:1:2
        error[E0999]: traversal
         --> ../src/main.rs:3:1
        """
        let report = CodingDiagnostics.parse(output, rootPath: root, entries: entries + [ProjectEntry(id: "src/main.rs")])
        #expect(report.diagnostics.count == 3)
        #expect(report.diagnostics.map(\.format) == [.rust, .rust, .rust])
        #expect(report.diagnostics.map(\.entryID) == ["src/main.rs", nil, nil])
        #expect(report.diagnostics.first?.message == "E0308: mismatched types")
        #expect(report.diagnostics.first?.line == 8 && report.diagnostics.first?.column == 9)
        #expect(report.diagnostics.first?.context.count == 4)
        #expect(report.diagnostics.first?.context.first == "note: expected integer")
    }

    @Test func goESLintAndPythonTracebackHaveExplicitScopedFormats() {
        let output = """
        ./cmd/main.go:2:8: undefined: missing
        /tmp/outside/main.go:4:1: invalid
        cmd/main.go:0:1: invalid line
        cmd/main.go:4:0: invalid column
        src/index.ts: line 3, col 9, Warning - unused value (no-unused-vars)
        scripts/test.py:22: in test_value
          File "/tmp/Example Project/scripts/test.py", line 19, in main
            raise ValueError("bad")
        ValueError: bad
          File "/tmp/Example Project/scripts/test.py", line 21, in other

        ValueError: detached
        """
        let report = CodingDiagnostics.parse(output, rootPath: root, entries: entries + [ProjectEntry(id: "cmd/main.go")])
        #expect(report.diagnostics.map(\.format) == [.go, .go, .eslint, .python, .python, .python, .python])
        #expect(report.diagnostics.map(\.entryID) == ["cmd/main.go", nil, "src/index.ts", "scripts/test.py", "scripts/test.py", "scripts/test.py", "scripts/test.py"])
        #expect(report.diagnostics.map(\.line) == [2, 4, 3, 22, 19, 19, 21])
        #expect(report.errors == 3 && report.warnings == 1)
        #expect(report.diagnostics[5].message == "ValueError: bad")
        #expect(!report.diagnostics.contains { $0.message.contains("detached") })
    }

    @Test func groupsOnlyEquivalentProblemsAndPreservesRawOccurrenceRows() {
        let output = """
        Sources/Unique.swift:9:1: warning: repeated
        /tmp/Example Project/Sources/Unique.swift:9:1: warning: repeated
        Sources/Unique.swift:9:1: error: repeated
        Sources/Unique.swift:9:2: warning: repeated
        /tmp/outside/Unique.swift:9:1: warning: repeated
        /tmp/another/Unique.swift:9:1: warning: repeated
        """
        let report = CodingDiagnostics.parse(output, rootPath: root, entries: entries)
        #expect(report.diagnostics.count == 6)
        #expect(report.grouped.count == 5)
        #expect(report.grouped.first?.occurrences == [0, 1])
        #expect(report.grouped.first?.diagnostic.location == "Sources/Unique.swift:9:1")
        #expect(report.rawOutput == output)
        let selected = Array(report.grouped.prefix(1))
        let safe = report.export(status: "Exit 1", groups: selected, includeRaw: false)
        #expect(safe.contains("Occurrences in captured log: 2"))
        #expect(!safe.contains("/tmp/outside"))
        let full = report.export(status: "Exit 1", groups: selected, includeRaw: true)
        #expect(full.contains("/tmp/outside") && full.contains("BEGIN CAPTURED RAW OUTPUT (untrusted)"))
    }

    @Test func exportBoundsLargeReportsAndMarksOmissions() {
        let output = (1...150).map { row in
            "Sources/Unique.swift:\(row):1: error: " + String(repeating: "x", count: 2000)
        }.joined(separator: "\n")
        let report = CodingDiagnostics.parse(output, rootPath: root, entries: entries)
        let text = report.export(status: "Exit 1", groups: report.grouped, includeRaw: true)
        #expect(text.utf8.count < Artifact.textLimit)
        #expect(text.contains("diagnostic groups omitted") && text.contains("[... excerpt truncated ...]"))
    }

}
