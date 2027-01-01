import XCTest
import SwiftUI
import UIKit
@testable import ChipmunkPhone

/// Real UIKit-hosted SwiftUI renderings of synthetic data at compact width.
/// No camera, network, Keychain, actual device or workspace contents.
final class CompanionVisualFixtureTests: XCTestCase {
    @MainActor
    func testCompactNativeCodingLayoutsAtDefaultAndAccessibilityTextSizes() async throws {
        let now = Date(), expiry = now + 900
        let catalog = CompanionCodingIndex(entries: [
            .init(ref: .init(area: .code, id: "main"), title: "Code"),
            .init(ref: .init(area: .code, id: "source:fixture"), title: "Shared source excerpt"),
            .init(ref: .init(area: .code, id: "diagnostics:fixture"), title: "Shared check diagnostics"),
            .init(ref: .init(area: .code, id: "activity:fixture"), title: "Check running on Mac", flags: [.running])
        ])
        try await render(VisualCodeHeader(index: catalog)
            .environment(\.dynamicTypeSize, .large), name: "Coding-compact-light", scheme: .light)
        try await render(VisualCodeHeader(index: catalog)
            .environment(\.dynamicTypeSize, .accessibility3), name: "Coding-compact-accessibility", scheme: .light)

        let client = WorkspaceClient(store: .memory(),
            directory: FileManager.default.temporaryDirectory.appendingPathComponent("synthetic-layout-" + UUID().uuidString))
        let source = SyncCodingSourceExcerpt(grantID: UUID(), path: "Sources/Fixture/Example.swift", reviewedAt: now,
            expires: expiry, lines: [
                .init(number: 21, text: "struct Example {", ending: .lf),
                .init(number: 22, text: "    let observedValue = 42", ending: .crlf),
                .init(number: 23, text: "    // This deliberately long synthetic code line should scroll horizontally, not clip the page.", ending: .lf),
                .init(number: 24, text: "}", ending: .none)
            ])
        XCTAssertTrue(source.valid)
        try await render(ScrollView {
            CompanionSourceExcerpt(excerpt: source).padding(14)
        }.environmentObject(client).environment(\.dynamicTypeSize, .large),
            name: "Coding-source-excerpt-dark", scheme: .dark)

        let diagnostic = SyncCodingDiagnostics(grantID: UUID(), requestID: UUID(),
            evidence: .init(runner: .swift, actualExit: 1, observation: .unconfirmed, observedCount: nil),
            observedAt: now, expires: expiry, parserLimited: false, rows: [
                .init(id: 1, source: "Sources/Fixture/LongExampleFilename.swift", line: 42, column: 3,
                      severity: .error, format: .compiler,
                      message: "A synthetic compiler error with a long explanatory sentence intended to wrap at a compact accessibility text size.",
                      context: ["Synthetic local context only."], occurrences: 2)
            ])
        XCTAssertTrue(diagnostic.valid)
        try await render(ScrollView {
            CompanionSharedDiagnostics(snapshot: diagnostic).padding(14)
        }.environmentObject(client).environment(\.dynamicTypeSize, .accessibility3),
            name: "Coding-diagnostics-accessibility", scheme: .light)

        let patch = """
        --- a/Sources/Fixture/Example.swift
        +++ b/Sources/Fixture/Example.swift
        @@ -1,2 +1,2 @@
         struct Example {
        -    let observedValue = 41
        +    let observedValue = 42 // A deliberately long synthetic line that must wrap at a compact accessibility width.
        """ + "\n"
        XCTAssertNotNil(CompanionPatchIndex.parse(patch))
        try await render(ScrollView {
            CompanionPatchView(blockID: "synthetic", text: patch, partial: false).padding(14)
        }.environmentObject(client).environment(\.dynamicTypeSize, .accessibility3),
            name: "Coding-patch-accessibility", scheme: .dark)
    }

    @MainActor
    func testLosslessLocalRecoveryPagedPreviewAtCompactAccessibilitySize() async throws {
        let text = String(repeating: "Synthetic local draft line 🐿️\r\n", count: 700)
        let snapshot = try XCTUnwrap(CompanionLocalRecoverySnapshot(
            origin: .draft(ref: SyncRef(area: .chats, id: "fixture"), baseRevision: "fixture"),
            peerID: UUID(), clientGeneration: 1, text: text))
        XCTAssertGreaterThan(snapshot.pages.count, 1)
        try await render(ScrollView {
            CompanionLocalRecoveryPreview(snapshot: snapshot, pageIndex: .constant(0)).padding(14)
        }.environment(\.dynamicTypeSize, .accessibility3), name: "Local-recovery-preview-accessibility", scheme: .dark)
    }

    // Unmodified Minimal JSON from the temporary Mac count-pages walkthrough.
    // This is a test fixture only. The app never supplies a sample result.
    private let exportedReceipt = #"""
        {
          "attested" : false,
          "editableFileCount" : 1,
          "historical" : true,
          "kind" : "chipmunk.workflow.receipt",
          "protectedFileCount" : 1,
          "rounds" : [
            {
              "additional" : [

              ],
              "editObserved" : true,
              "editedFileCount" : 1,
              "input" : {
                "actualExit" : 1,
                "confirmed" : false,
                "observation" : "testsObserved",
                "observedCount" : 3,
                "purpose" : "namedTest",
                "runner" : "Python",
                "sourceBound" : false
              },
              "number" : 1,
              "primary" : {
                "actualExit" : 0,
                "confirmed" : true,
                "observation" : "testsObserved",
                "observedCount" : 3,
                "purpose" : "namedTest",
                "runner" : "Python",
                "sourceBound" : false
              },
              "suiteConfirmed" : true
            }
          ],
          "schemaVersion" : 1,
          "selectedSourceCount" : 1,
          "verificationOnly" : false
        }
        """#

    @MainActor func testMacExportInTheOfflineReaderAtBothTextSizes() async throws {
        let recorded = try XCTUnwrap(CodingPortableReceipt.read(exportedReceipt))
        let first = try XCTUnwrap(recorded.rounds.first)
        XCTAssertEqual(first.input?.actualExit, 1)
        XCTAssertEqual(first.primary.actualExit, 0)
        XCTAssertEqual(first.primary.observedCount, 3)
        XCTAssertTrue(first.suiteConfirmed)
        XCTAssertTrue(recorded.historical && !recorded.attested)
        XCTAssertEqual(try recorded.json(), exportedReceipt)
        for (name, scheme, size) in [
            ("Receipt-light", ColorScheme.light, DynamicTypeSize.large),
            ("Receipt-dark", .dark, .large),
            ("Receipt-accessibility", .light, .accessibility3)
        ] {
            try await render(ScrollView {
                CompanionReceiptSummary(receipt: recorded).padding(14)
            }.environment(\.dynamicTypeSize, size), name: name, scheme: scheme)
        }
    }

    func testOfflineViewerRejectsMalformedOrContradictoryReceipts() {
        for (from, to) in [
            ("\"attested\" : false", "\"attested\" : true"),
            ("\"schemaVersion\" : 1", "\"schemaVersion\" : 2"),
            ("\"historical\" : true", "\"historical\" : false"),
            ("\"editableFileCount\" : 1", "\"editableFileCount\" : 0"),
            ("\"Python\"", "\"anything.py\""),
            ("\"actualExit\" : 0", "\"actualExit\" : 7"),
            ("\"observedCount\" : 3", "\"observedCount\" : 0"),
            ("\"editedFileCount\" : 1", "\"editedFileCount\" : 2"),
            ("\"number\" : 1", "\"number\" : 1, \"number\" : 1"),
            ("\"kind\" :", "\"source\" : \"unexpected\", \"kind\" :"),
            ("\"suiteConfirmed\" : true", "\"suiteConfirmed\" : false"),
            ("\"testsObserved\"", "\"testCountUnconfirmed\"")
        ] {
            let candidate = exportedReceipt.replacingOccurrences(of: from, with: to)
            XCTAssertNotEqual(candidate, exportedReceipt)
            XCTAssertNil(CodingPortableReceipt.read(candidate))
        }
        XCTAssertNil(CodingPortableReceipt.read(String(repeating: " ", count: 32768) + exportedReceipt))
        XCTAssertNil(CodingPortableReceipt.read(exportedReceipt + exportedReceipt))
        XCTAssertNil(CodingPortableReceipt.read("a detailed report"))
    }

    @MainActor
    func testActualLocalMergeProposalAndOverlapReviewAtCompactLightAndDarkSizes() async throws {
        let base = "let first = 1\nlet middle = 2\nlet last = 3\n"
        let mac = "let first = 10\nlet middle = 2\nlet last = 3\n"
        let local = "let first = 1\nlet middle = 2\nlet last = 30\n"
        guard case .proposal(let merged) = CompanionThreeWayMerge.propose(base: base, mac: mac, local: local) else {
            XCTFail("Expected a conservative nonoverlapping proposal"); return
        }
        XCTAssertEqual(merged.text, "let first = 10\nlet middle = 2\nlet last = 30\n")
        let review = CompanionDraftMergeReview(ref: .init(area: .artifacts, id: "fixture"),
            baseRevision: "fixture-base", currentRevision: "fixture-current", base: base,
            current: mac, local: local, peerID: UUID(), clientGeneration: 1, proposal: merged)
        try await render(ScrollView {
            CompanionLocalMergeReviewPane(availability: .proposal(review), retain: { _ in
                XCTFail("Rendering must not retain or send a draft")
            }).padding(14)
        }.environment(\.dynamicTypeSize, .large), name: "Local-merge-proposal-compact-light", scheme: .light)

        let conflicting = "let first = 99\nlet middle = 2\nlet last = 3\n"
        guard case .conflict(let macLine, let localLine) = CompanionThreeWayMerge.propose(base: base, mac: mac, local: conflicting) else {
            XCTFail("Expected overlap with no merge candidate"); return
        }
        try await render(ScrollView {
            CompanionLocalMergeReviewPane(availability: .conflict(macLine: macLine, localLine: localLine), retain: { _ in
                XCTFail("Overlapping edits must not present a retain action")
            }).padding(14)
        }.environment(\.dynamicTypeSize, .accessibility3), name: "Local-merge-overlap-accessibility-dark", scheme: .dark)
    }

    private struct VisualCodeHeader: View {
        let index: CompanionCodingIndex
        @State private var selection = CompanionCodingIndex.Filter.shared
        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Code").font(.system(.largeTitle, design: .serif, weight: .bold))
                    CompanionCodingFilterBar(index: index, online: true, selection: $selection)
                    Text("Shared source excerpts").font(.headline)
                    VStack(alignment: .leading, spacing: 5) {
                        Label("Shared source excerpt", systemImage: "doc.text").font(.headline)
                        Text("Selected physical lines · live only").font(.callout).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
                    Text("Shared check diagnostics").font(.headline)
                    VStack(alignment: .leading, spacing: 5) {
                        Label("Shared check diagnostics", systemImage: "lock.shield").font(.headline)
                        Text("Selected historical problems").font(.callout).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
                }.padding(14)
            }
        }
    }

    @MainActor
    private func render<V: View>(_ fixture: V, name: String, scheme: ColorScheme) async throws {
        let size = CGSize(width: 320, height: 568)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
        let container = UIViewController()
        window.rootViewController = container
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }

        let hosted = UIHostingController(rootView: fixture.frame(width: size.width, height: size.height)
            .background(Color.companionPaper).preferredColorScheme(scheme).tint(Color.companionAccent))
        container.addChild(hosted)
        hosted.view.frame = CGRect(origin: .zero, size: size)
        hosted.view.autoresizingMask = []
        container.view.addSubview(hosted.view)
        hosted.didMove(toParent: container)
        container.view.setNeedsLayout(); container.view.layoutIfNeeded()
        hosted.view.setNeedsLayout(); hosted.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(hosted.view.bounds.width, size.width)
        XCTAssertEqual(hosted.view.bounds.height, size.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1; format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        var rendered = false
        let image = renderer.image { _ in
            rendered = hosted.view.drawHierarchy(in: hosted.view.bounds, afterScreenUpdates: true)
        }
        XCTAssertTrue(rendered, "The synthetic native view should render a screenshot.")
        let cgImage = try XCTUnwrap(image.cgImage)
        XCTAssertEqual(cgImage.width, 320); XCTAssertEqual(cgImage.height, 568)
        let attachment = XCTAttachment(image: image)
        attachment.name = name; attachment.lifetime = .keepAlways
        add(attachment)
        hosted.willMove(toParent: nil)
        hosted.view.removeFromSuperview()
        hosted.removeFromParent()
    }
}
