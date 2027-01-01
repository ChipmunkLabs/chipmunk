import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

/// These checks use presentation components and literal synthetic names,
/// not repository discovery, a Git subprocess, or model/provider access.
@MainActor
struct ProjectGitUXLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @Test func ordinaryGitCopyNamesLocalSnapshotsAndPreservesEstablishedLayerIdentity() {
        let head = ProjectGitHistory.Ref(id: "HEAD", oid: String(repeating: "1", count: 40))
        let local = ProjectGitHistory.Ref(id: "refs/heads/main", oid: String(repeating: "2", count: 40))
        let remote = ProjectGitHistory.Ref(id: "refs/remotes/origin/main", oid: String(repeating: "3", count: 40))
        let tag = ProjectGitHistory.Ref(id: "refs/tags/v1.0", oid: String(repeating: "4", count: 40))
        #expect(head.historyPickerLabel == "Current checkout (HEAD)")
        #expect(local.historyPickerLabel == "Local branch · main")
        #expect(remote.historyPickerLabel == "Remote-tracking (local) · origin/main")
        #expect(tag.historyPickerLabel == "Tag · v1.0")
        #expect(ProjectGitChanges.Layer.staged.rawValue == "Index")
        #expect(ProjectGitChanges.Layer.unstaged.rawValue == "Working files")
        #expect(ProjectGitChanges.Layer.staged.workspaceDisplayName == "Staged")
        #expect(ProjectGitChanges.Layer.unstaged.workspaceDisplayName == "Unstaged")
        #expect(ProjectGitChanges.Layer.staged.workspaceDisplayCaption.contains("Next commit"))
        #expect(ProjectGitChanges.Layer.unstaged.workspaceDisplayCaption.contains("Disk edits"))
        #expect(ProjectGitHistoryNoMatchesView.title == "No matching commits")
        #expect(ProjectGitHistoryNoMatchesView.clearAccessibility == "Clear commit search")
        #expect(ProjectGitHistoryNoMatchesView.explanation(partial: true).contains("Only the displayed local history"))
        #expect(!ProjectGitHistoryNoMatchesView.explanation(partial: false).contains("Only the displayed local history"))
        #expect(ProjectGitCompareSwapButton.accessibilityTitle == "Swap left and right snapshots")
        #expect(ProjectGitCompareDoneButton.accessibilityTitle == "Close Git workspace")
        let one = ProjectGitCompareSideSummary(side: .left, name: "main", count: 1)
        let many = ProjectGitCompareSideSummary(side: .right, name: "origin/main", count: 3)
        #expect(one.title == "Only in left snapshot")
        #expect(one.spokenSummary == "Left snapshot, main, 1 unique commit")
        #expect(many.spokenSummary == "Right snapshot, origin/main, 3 unique commits")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_GIT_UX_LAYOUT"] == "1"))
    func syntheticHistoryEmptyAndNamedCompareControlsRenderBothAppearancesWithoutGit() async throws {
        _ = NSApplication.shared
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/git-ux-layout")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let width: CGFloat = 708, height: CGFloat = 430
            let panel = VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Compare local history").font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    ProjectGitCompareSwapButton(enabled: true, action: {})
                    ProjectGitCompareDoneButton(action: {})
                }
                HStack(spacing: 12) {
                    ProjectGitCompareSideSummary(side: .left, name: "main", count: 1)
                    Divider().frame(height: 45)
                    ProjectGitCompareSideSummary(side: .right, name: "origin/review/fix-calculator", count: 3)
                }.padding(10).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                Divider()
                Text("Commit search · local snapshot").font(.caption.weight(.semibold))
                ProjectGitHistoryNoMatchesView(partial: true, clear: {})
            }.padding(18).frame(width: width, height: height)
                .environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                .background(WorkspaceBackground()).environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: panel)
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host; window.orderBack(nil)
            defer { window.orderOut(nil); Self.retainedWindows.append(window) }
            try await Task.sleep(nanoseconds: 350_000_000)
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            #expect(bitmap.pixelsWide >= Int(width) && bitmap.pixelsHigh >= Int(height) && png.count > 5_000)
            try png.write(to: output.appendingPathComponent(scheme == .dark ? "history-compare-dark.png" : "history-compare-light.png"))
        }
    }
}
