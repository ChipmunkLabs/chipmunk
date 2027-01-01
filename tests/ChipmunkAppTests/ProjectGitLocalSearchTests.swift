import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectGitLocalSearchTests {
    private static var retainedWindows: [NSWindow] = []
    private var inventory: [ProjectGitHistory.Ref] {
        [ .init(id: "HEAD", oid: String(repeating: "1", count: 40)),
          .init(id: "refs/heads/main", oid: String(repeating: "2", count: 40)),
          .init(id: "refs/heads/fix-café", oid: String(repeating: "3", count: 40)),
          .init(id: "refs/remotes/origin/main", oid: String(repeating: "4", count: 40)),
          .init(id: "refs/tags/v1.2", oid: String(repeating: "5", count: 40)) ]
    }
    @Test func refSearchRetainsExactTwoSelectedRowsOutsideFilterAndOriginalIndices() {
        let original = inventory
        let result = ProjectGitLocalSearch.refs(original, query: "CAFE", retaining: [1, 3])
        #expect(result.matchCount == 1 && result.retainedCount == 2)
        #expect(result.rows.map(\.inventoryIndex) == [1, 2, 3])
        #expect(result.rows.map(\.retainedOutsideSearch) == [true, false, true])
        #expect(result.rows[0].value == original[1] && result.rows[2].value == original[3])
        #expect(ProjectGitLocalSearch.refStatus(result, partial: true)?.contains("Selected snapshots stay visible") == true)
        let absent = ProjectGitLocalSearch.refs(original, query: "missing-local-ref", retaining: [1, 3])
        #expect(absent.matchCount == 0 && absent.rows.map(\.inventoryIndex) == [1, 3])
        #expect(ProjectGitLocalSearch.refStatus(absent, partial: false)?.hasPrefix("No matching local snapshots.") == true)
        let exactID = ProjectGitLocalSearch.refs(original, query: "55555555", retaining: [])
        #expect(exactID.rows.map(\.inventoryIndex) == [4] && exactID.matchCount == 1)
        let all = ProjectGitLocalSearch.refs(original, query: "", retaining: [1, 3])
        #expect(all.rows.map(\.inventoryIndex) == Array(original.indices) && all.retainedCount == 0)
    }
    @Test func commitSearchRetainsSelectedCommitWhenHiddenOrNoMatchWithoutSelectingAnother() {
        let first = ProjectGitHistory.Commit(id: String(repeating: "1", count: 40), parents: [], date: Date(timeIntervalSince1970: 1), author: "Alex", subject: "Initial calculator")
        let second = ProjectGitHistory.Commit(id: String(repeating: "2", count: 40), parents: [first.id], date: Date(timeIntervalSince1970: 2), author: "Sam", subject: "Repair rounding")
        let rows = [first, second]
        let selected = ProjectGitLocalSearch.commits(rows, query: "rounding", selectedID: first.id)
        #expect(selected.matchCount == 1 && selected.retainedCount == 1)
        #expect(selected.rows[0].value == first && selected.rows[0].retainedOutsideSearch)
        #expect(ProjectGitLocalSearch.retainedCommitStatus(selected, partial: false) == "Your selected commit is retained outside the search.")
        let absent = ProjectGitLocalSearch.commits(rows, query: "no match", selectedID: first.id)
        #expect(absent.matchCount == 0 && absent.rows.count == 1 && absent.rows.first?.value.id == first.id)
        #expect(ProjectGitLocalSearch.retainedCommitStatus(absent, partial: true)?.hasPrefix("No matching commits.") == true)
        let none = ProjectGitLocalSearch.commits(rows, query: "no match", selectedID: nil)
        #expect(none.rows.isEmpty && none.matchCount == 0)
    }
    @Test func boundedQueryPreservesWholeScalarAndEmptyInventoryHasClearStatus() {
        let input = String(repeating: "a", count: 511) + "🐿" + "tail"
        let capped = ProjectGitLocalSearch.boundedQuery(input)
        #expect(capped.utf8.count == 511 && input.utf8.starts(with: capped.utf8))
        let normal = "café / π"
        #expect(ProjectGitLocalSearch.boundedQuery(normal).utf8.elementsEqual(normal.utf8))
        let empty = ProjectGitLocalSearch.refs([], query: "main", retaining: [])
        #expect(ProjectGitLocalSearch.refStatus(empty, partial: false) == "No local snapshots available to search.")
        #expect(ProjectGitRefSearchField.clearTitle == "Clear reference search")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_GIT_REF_SEARCH_LAYOUT"] == "1"))
    func syntheticLocalRefSearchAndRetainedPickerRenderBothAppearancesWithoutGit() async throws {
        _ = NSApplication.shared
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/git-ref-search-layout")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let refs = inventory
        for scheme in [ColorScheme.light, .dark] {
            let width: CGFloat = 710, height: CGFloat = 370
            let result = ProjectGitLocalSearch.refs(refs, query: "no matching branch", retaining: [1, 3])
            let panel = VStack(alignment: .leading, spacing: 14) {
                Text("Compare local history").font(.headline).accessibilityAddTraits(.isHeader)
                ProjectGitRefSearchField(query: .constant("no matching branch"), result: result, partial: true, loading: false)
                HStack {
                    Picker("Left snapshot", selection: .constant(1)) {
                        ForEach(result.rows) { row in Text(verbatim: row.value.historyPickerLabel + " · selected (outside filter)").tag(row.inventoryIndex) }
                    }
                    ProjectGitCompareSwapButton(enabled: true, action: {})
                    Picker("Right snapshot", selection: .constant(3)) {
                        ForEach(result.rows) { row in Text(verbatim: row.value.historyPickerLabel + " · selected (outside filter)").tag(row.inventoryIndex) }
                    }
                }
                Divider()
                Text("Your selected snapshots remain available; refresh is separate.").font(.callout).foregroundStyle(Color.readableSecondary)
                Spacer()
            }.padding(18).frame(width: width, height: height)
                .environment(\.workspaceTheme, WorkspaceTheme.chipmunk).background(WorkspaceBackground()).environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: panel)
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host; window.orderBack(nil)
            defer { window.orderOut(nil); Self.retainedWindows.append(window) }
            try await Task.sleep(nanoseconds: 350_000_000); host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            #expect(bitmap.pixelsWide >= Int(width) && bitmap.pixelsHigh >= Int(height) && png.count > 5_000)
            try png.write(to: output.appendingPathComponent(scheme == .dark ? "ref-search-dark.png" : "ref-search-light.png"))
        }
    }
}
