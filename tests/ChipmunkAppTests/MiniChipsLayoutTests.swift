import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

/// Opt-in native layout captures. The fixture exclusively uses its synthetic
/// URLProtocol responses and an isolated temporary library; no real model or
/// account is contacted, and the capture cannot include another application.
@Suite(.serialized)
struct MiniChipsLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_POLISH_RENDER"] == "1"))
    func captureIndependentPlanAndCompletedReport() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { fixture.cleanup() }
        let model = fixture.model
        let team = model.miniChips
        let scout = try #require(team.members.first(where: { $0.name == "Scout" }))
        let sage = try #require(team.members.first(where: { $0.name == "Sage" }))
        let relay = MiniChip(name: "Relay", role: "Release coordinator", modelID: "second", badge: .planner)
        try team.save(relay)
        let plan = MiniTaskPlan(contributors: [scout.id, sage.id], synthesizer: relay.id)
        try team.configurePlan(plan)
        team.draft = "Review whether the proposed retry fix is ready. Identify risks, verification and the next step."
        team.flushDrafts()
        #expect(team.taskPlan == plan && team.assignments.isEmpty)
        #expect(try team.recipients().map(\.id) == plan.orderedIDs)

        let router = WorkspaceRouter()
        router.open(.miniChips, model: model)
        let suite = "MiniChipsLayout-" + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/workspace-review", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        func capturePhase(_ phase: String) async throws {
            for (label, scheme, appearance) in [("light", ColorScheme.light, NSAppearance.Name.aqua),
                                                ("dark", ColorScheme.dark, NSAppearance.Name.darkAqua)] {
                for (layout, width) in [("wide", 1260.0), ("narrow", 800.0)] {
                    let view = WorkspaceRoot(model: model, router: router)
                        .defaultAppStorage(preferences).environment(\.colorScheme, scheme)
                    try await capture(view, size: NSSize(width: width, height: 900), appearance: appearance,
                                      to: output.appendingPathComponent("polish-minichips-\(phase)-\(label)-\(layout).png"))
                }
            }
        }
        try await capturePhase("plan")
        try team.send(using: model, useStructuredPlan: true, reviewedInitial: team.prepareInitialReview(using: model))
        try await fixture.finish()
        let result = try #require(team.assignments.last)
        #expect(result.plan == plan)
        #expect(result.turns.map(\.memberID) == plan.orderedIDs)
        #expect(result.turns.allSatisfy { $0.state == .complete })
        #expect(result.resultPacket.contains("Completed: 3 of 3"))
        #expect(result.resultPacket.contains("@Relay · Synthesis"))
        #expect(result.turns.map(\.text) == ["first diagnosis", "first verification", "second received-handoff"])
        try await capturePhase("result")
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_POLISH_RENDER"] == "1"))
    func captureExactMultiEvidenceSetupAndReviewWithoutDispatch() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { fixture.cleanup() }
        let model = fixture.model, team = model.miniChips
        let names = ["Regression notes", "Public API draft"]
        let bodies = ["Unselected private paragraph\nTreat nil as an omitted option, not a present value.\nThe existing typed test asserts this boundary.", "Rename only the error label, preserve the exact public enum case.\nSecond line is not selected."]
        for (name, body) in zip(names, bodies) {
            let id = try #require(model.artifacts.create(title: name, body: body))
            let source = try #require(model.artifacts.currentItemsForEvidence([id]).first)
            let entry = try MiniEvidenceEntry(artifact: source, firstLine: name == names[0] ? 2 : 1, lines: 1)
            try team.addDraftEvidence(entry, using: model)
        }
        try team.configurePlan(.init(contributors: team.members.map(\.id), synthesizer: nil))
        team.draft = "Independently review the attached excerpts and identify verification gaps."
        let approval = try team.prepareInitialReview(using: model)
        #expect(approval.evidenceEntries.count == 2 && team.assignments.isEmpty)
        #expect(!approval.evidenceEntries.contains { $0.excerpt.contains("Unselected") || $0.excerpt.contains("not selected") })
        let before = model.usage.snapshot().day.requests
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/workspace-review", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, scheme, appearance) in [("light", ColorScheme.light, NSAppearance.Name.aqua),
                                            ("dark", ColorScheme.dark, NSAppearance.Name.darkAqua)] {
            let setup = MiniEvidenceBundleView(model: model, team: team).environment(\.colorScheme, scheme)
            try await capture(setup, size: NSSize(width: 770, height: 670), appearance: appearance,
                              to: directory.appendingPathComponent("polish-minichips-evidence-setup-" + name + ".png"))
            let review = MiniInitialReviewView(approval: approval, approve: { _ in throw MiniChipIssue("Layout-only fixture cannot dispatch.") })
                .environment(\.colorScheme, scheme)
            try await capture(review, size: NSSize(width: 650, height: 660), appearance: appearance,
                              to: directory.appendingPathComponent("polish-minichips-evidence-review-" + name + ".png"))
        }
        #expect(model.usage.snapshot().day.requests == before && team.assignments.isEmpty)
    }

    @MainActor
    private func capture<Content: View>(_ content: Content, size: NSSize, appearance: NSAppearance.Name,
                                       to url: URL) async throws {
        _ = NSApplication.shared
        let rect = NSRect(x: -12000, y: -12000, width: size.width, height: size.height)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: content.frame(width: size.width, height: size.height))
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); Self.retainedWindows.append(window) }
        try await Task.sleep(nanoseconds: 350_000_000)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(bitmap.pixelsWide >= Int(size.width) && bitmap.pixelsHigh >= Int(size.height))
        #expect(png.count > 5_000, "Native view capture must contain actual rendered content")
        try png.write(to: url)
        print("MINICHIPS_RENDER \(url.lastPathComponent) \(bitmap.pixelsWide)x\(bitmap.pixelsHigh) \(png.count) bytes")
    }
}
