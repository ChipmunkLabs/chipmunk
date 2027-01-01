import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectGitWorkspaceLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_GIT_WORKSPACE_LAYOUT"] == "1"))
    func actualGitPanelsWithRealDisposableBackendDataInBothAppearances() async throws {
        _ = NSApplication.shared
        let graphFixture = ScratchProject(), conflictFixture = ScratchProject()
        defer { graphFixture.cleanup(); conflictFixture.cleanup() }
        let graph = try await makeGraph(graphFixture)
        let conflict = try await makeConflict(conflictFixture)
        let history = try ProjectGitHistory(root: ProjectFolderScope(graphFixture.url))
        let comparison = try await history.compare(base: graph.base, target: graph.left)
        let bundle = try await history.prepareReviewBundle(comparison.changes, in: comparison)
        let export = try await history.preparePatchExport(comparison.changes, in: comparison)
        #expect(bundle.changes.count == 2 && export.review.patch.paths.count == 2)
        let refs = try await history.refs().items
        let left = try #require(refs.first { $0.id == "refs/heads/left" })
        let right = try #require(refs.first { $0.id == "refs/heads/right" })
        let divergence = try await history.divergence(left: left, right: right)
        #expect(divergence.relationship == .diverged && divergence.mergeBases == [graph.base])
        #expect(conflict.preview.regions.count == 1)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/git-workspace-layout")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        for scheme in [ColorScheme.light, .dark] {
            let rows: [ProjectGitReviewBundleSheet.Row] = bundle.changes.map {
                .init(path: $0.id, kind: $0.kind.rawValue, versions: "\($0.old?.oid.prefix(12) ?? "absent") → \($0.new?.oid.prefix(12) ?? "absent")")
            }
            let panels: [(String, CGFloat, CGFloat, AnyView)] = [
                ("checked-review", 960, 620, AnyView(ProjectGitReviewBundleSheet(title: "Review committed changes",
                    detail: bundle.title, explanation: "Exact two committed source snapshots read from a disposable fixture. No project file or index mutation.",
                    rows: rows, patch: bundle.patch, replacing: true, transferring: .constant(false), issue: .constant(nil), open: {}))),
                ("patch-checkpoint", 900, 650, AnyView(ProjectGitPatchExportSheet(review: export.review, saving: .constant(false),
                    issue: .constant(nil), choose: { _, _ in }))),
                ("branch-graph", 1038, 525, AnyView(ProjectGitDivergenceResultView(item: divergence,
                    selectedBase: .constant(divergence.mergeBases.first), loading: false, stale: false, inspect: { _, _ in }))),
                ("conflict-analysis", 960, 700, AnyView(ProjectGitConflictAnalysisSheet(analysis: conflict,
                    copying: .constant(false), issue: .constant(nil), notice: .constant(nil), copyCandidate: {})))
            ]
            for (name, width, height, panel) in panels {
                let hosted = NSHostingView(rootView: panel.frame(width: width, height: height)
                    .environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                    .background(WorkspaceBackground()).environment(\.colorScheme, scheme))
                let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = hosted; window.orderBack(nil)
                defer { window.orderOut(nil); Self.retainedWindows.append(window) }
                try await Task.sleep(nanoseconds: 350_000_000)
                hosted.layoutSubtreeIfNeeded()
                let bitmap = try #require(hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds))
                hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                #expect(bitmap.pixelsWide >= Int(width) && bitmap.pixelsHigh >= Int(height) && png.count > 5_000)
                try png.write(to: output.appendingPathComponent(name + (scheme == .dark ? "-dark.png" : "-light.png")))
            }
        }
    }

    private func commit(_ f: ScratchProject, parents: [String] = [], subject: String) async throws -> String {
        let tree = try await f.git(["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
        var args = ["-c", "user.name=Fixture Developer", "-c", "user.email=fixture@example.invalid", "commit-tree", tree]
        for parent in parents { args += ["-p", parent] }
        args += ["-m", subject]
        return try await f.git(args).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func makeGraph(_ f: ScratchProject) async throws -> (base: String, left: String, right: String) {
        try f.write("Sources/Workspace/CalculationController.swift", "func total(_ a: Int, _ b: Int) -> Int {\n    a - b\n}\n")
        try f.write("Tests/CalculationControllerTests.swift", "func testTotal() {\n    assert(total(3, 4) == 7)\n}\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "-A"])
        let base = try await commit(f, subject: "Add sample calculator and test")
        try f.write("Sources/Workspace/CalculationController.swift", "func total(_ a: Int, _ b: Int) -> Int {\n    a + b\n}\n")
        try f.write("Tests/CalculationControllerTests.swift", "func testTotal() {\n    assert(total(3, 4) == 7)\n    assert(total(-1, 1) == 0)\n}\n")
        _ = try await f.git(["add", "-A"])
        let left = try await commit(f, parents: [base], subject: "Correct sum and add signed regression")
        try f.write("Sources/Workspace/CalculationController.swift", "func total(_ a: Int, _ b: Int) -> Int {\n    abs(a) + abs(b)\n}\n")
        _ = try await f.git(["add", "-A"])
        let right = try await commit(f, parents: [base], subject: "Explore absolute value variant")
        for (name, oid) in [("sample", base), ("left", left), ("right", right)] { _ = try await f.git(["update-ref", "refs/heads/" + name, oid]) }
        return (base, left, right)
    }

    private func makeConflict(_ f: ScratchProject) async throws -> ProjectGitChanges.ConflictAnalysis {
        try f.write("Sources/Controller.swift", "func evaluate() -> Int {\n    return 1\n}\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "-A"])
        let base = try await commit(f, subject: "Base calculation")
        try f.write("Sources/Controller.swift", "func evaluate() -> Int {\n    return 2\n}\n")
        _ = try await f.git(["add", "-A"])
        let ours = try await commit(f, parents: [base], subject: "Double calculation")
        try f.write("Sources/Controller.swift", "func evaluate() -> Int {\n    return 3\n}\n")
        _ = try await f.git(["add", "-A"])
        let theirs = try await commit(f, parents: [base], subject: "Triple calculation")
        _ = try await f.git(["update-ref", "refs/heads/sample", ours])
        _ = try await f.git(["read-tree", ours])
        _ = try await f.git(["read-tree", "-i", "-m", base, ours, theirs])
        let service = try ProjectGitChanges(root: ProjectFolderScope(f.url))
        let snapshot = try await service.capture()
        let row = try #require(snapshot.rows(in: .conflicts).first)
        return try await service.analyzeConflict(row, in: snapshot)
    }
}
