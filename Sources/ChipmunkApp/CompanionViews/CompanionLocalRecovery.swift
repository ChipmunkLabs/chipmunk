import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Explicit owner-selected local draft or original pending text, never a
/// host document/share, connection ID export, model operation or replay.
struct CompanionLocalRecoverySnapshot: Identifiable, Equatable {
    enum Origin: Equatable {
        case draft(ref: SyncRef, baseRevision: String)
        case pending(id: UUID, fingerprint: String)
        var title: String {
            switch self { case .draft: return "Device-local draft"; case .pending: return "Original pending text" }
        }
        var filename: String {
            switch self { case .draft: return "Chipmunk-local-draft.txt"; case .pending: return "Chipmunk-pending-text.txt" }
        }
    }
    static let maximumBytes = 2 * 1024 * 1024
    static let previewPageBytes = 16 * 1024
    let id = UUID()
    let origin: Origin
    let peerID: UUID
    let clientGeneration: Int
    let bytes: Data
    let pages: [Range<Int>]
    let capturedAt: Date

    init?(origin: Origin, peerID: UUID, clientGeneration: Int, text: String, capturedAt: Date = Date()) {
        let exact = Data(text.utf8)
        guard exact.count <= Self.maximumBytes else { return nil }
        self.origin = origin; self.peerID = peerID; self.clientGeneration = clientGeneration
        self.bytes = exact; self.capturedAt = capturedAt
        var parts = [Range<Int>](), offset = 0
        while offset < exact.count {
            var end = min(offset + Self.previewPageBytes, exact.count)
            // Move a UTF-8 continuation boundary back to its scalar start;
            // never replace a split scalar or normalize any physical bytes.
            while end < exact.count, end > offset, exact[end] & 0xC0 == 0x80 { end -= 1 }
            guard end > offset else { return nil }
            parts.append(offset..<end); offset = end
        }
        pages = parts.isEmpty ? [0..<0] : parts
    }

    func page(_ index: Int) -> String? {
        guard pages.indices.contains(index) else { return nil }
        let raw = bytes[pages[index]]
        let value = String(decoding: raw, as: UTF8.self)
        guard Data(value.utf8) == raw else { return nil }
        return value
    }
    var exactText: String? {
        let text = String(decoding: bytes, as: UTF8.self)
        return Data(text.utf8) == bytes ? text : nil
    }
}

/// Only the selected immutable text bytes leave the app through the explicit
/// system file exporter. No IDs, paths, base revisions, titles, action type,
/// credentials, metadata or hidden host data are added to the exported file.
struct CompanionLocalRecoveryFile: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    let bytes: Data
    init(bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
    func exactFileWrapper() -> FileWrapper { FileWrapper(regularFileWithContents: bytes) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { exactFileWrapper() }
}

struct CompanionLocalRecoverySheet: View {
    let snapshot: CompanionLocalRecoverySnapshot
    @EnvironmentObject private var client: WorkspaceClient
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var pageIndex = 0
    @State private var copied = false
    @State private var showExportConfirmation = false
    @State private var exporting = false
    @State private var file: CompanionLocalRecoveryFile?
    @State private var issue: String?
    @State private var notice: String?
    private var current: Bool { client.localRecoveryStillCurrent(snapshot) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    Label(snapshot.origin.title, systemImage: "tray.and.arrow.up")
                        .font(.headline).accessibilityAddTraits(.isHeader)
                    Text("Selected on this device · \(snapshot.bytes.count.formatted()) UTF-8 bytes")
                        .font(.caption).foregroundStyle(.secondary)
                    if current {
                        Text("This is the exact local text, not a saved Mac version or an authorization to send the request. Back it up without reconnecting or running anything.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        preview
                        controls
                    } else {
                        Label("The selected local text is no longer current or available through this pairing.", systemImage: "lock")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Text("Close this preview to select the latest local draft or pending operation. Nothing has been copied or exported automatically.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let issue { Label(issue, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(Color.companionAccent) }
                    if let notice { Text(notice).font(.callout).foregroundStyle(.secondary) }
                }.companionPage()
            }
            .background(Color.companionPaper.ignoresSafeArea())
            .companionTitle("Review local backup")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Export an unencrypted text file?", isPresented: $showExportConfirmation, titleVisibility: .visible) {
                Button("Choose file destination…") { prepareExport() }
                Button("Cancel", role: .cancel) { }
            } message: { Text("The selected exact text will leave Chipmunk's encrypted local storage. Choose a trusted destination in the system file picker. No action is sent to the Mac.") }
            .fileExporter(isPresented: $exporting, document: file, contentType: .plainText, defaultFilename: snapshot.origin.filename) { result in
                file = nil
                switch result {
                case .success: notice = "Selected text exported through the system file picker. No Mac action was sent."
                case .failure: issue = "The system could not export the selected text. Nothing was sent to the Mac."
                }
            }
            .onChange(of: current) { visible in
                if !visible { file = nil; exporting = false; showExportConfirmation = false; copied = false }
            }
        }
        .companionSensitiveSheetCover()
    }

    private var preview: some View { CompanionLocalRecoveryPreview(snapshot: snapshot, pageIndex: $pageIndex) }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Copy or export selected text only").font(.subheadline.weight(.semibold))
            Text("Any file you choose to export will be ordinary UTF-8 text, not an encrypted Chipmunk backup. Keep private text in a trusted location.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Button { copy() } label: {
                    Label(copied ? "Copied" : "Copy all text", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }.buttonStyle(.bordered).disabled(!current).accessibilityIdentifier("copy-local-recovery")
                Button { showExportConfirmation = true } label: {
                    Label("Export text file…", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }.buttonStyle(.borderedProminent).disabled(!current).accessibilityIdentifier("export-local-recovery")
            }
            #if os(iOS)
            Text("Copy all text uses this iPhone's local clipboard, without Handoff.").font(.caption2).foregroundStyle(.secondary)
            #endif
        }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
    }

    private func copy() {
        guard client.localRecoveryStillCurrent(snapshot), let text = snapshot.exactText else { return }
        #if os(iOS)
        UIPasteboard.general.setObjects([text as NSString], localOnly: true, expirationDate: nil)
        #else
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(text, forType: .string) else { issue = "The clipboard could not be updated."; return }
        #endif
        copied = true; notice = "Selected text copied. No Mac action was sent."; issue = nil
    }

    private func prepareExport() {
        guard client.localRecoveryStillCurrent(snapshot), snapshot.exactText != nil else { return }
        file = .init(bytes: snapshot.bytes); issue = nil; notice = nil; exporting = true
    }
}

/// Pure paged preview used by the recovery sheet and synthetic native layout
/// qualification; the parent still owns all current-selection/copy/export checks.
struct CompanionLocalRecoveryPreview: View {
    let snapshot: CompanionLocalRecoverySnapshot
    @Binding var pageIndex: Int
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Exact selected text").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            let range = snapshot.pages[pageIndex]
            Text(snapshot.bytes.isEmpty ? "Empty text" : "Page \(pageIndex + 1) of \(snapshot.pages.count) · bytes \(range.lowerBound + 1)–\(range.upperBound)")
                .font(.caption).foregroundStyle(.secondary)
            if snapshot.pages.count > 1 {
                let paging = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
                paging {
                    Button { pageIndex = max(0, pageIndex - 1) } label: { Label("Previous", systemImage: "chevron.left") }
                        .buttonStyle(.bordered).disabled(pageIndex == 0)
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    Button { pageIndex = min(snapshot.pages.count - 1, pageIndex + 1) } label: { Label("Next", systemImage: "chevron.right") }
                        .buttonStyle(.bordered).disabled(pageIndex == snapshot.pages.count - 1)
                }
                Text("Preview is paged without truncation; copy and export include every selected byte.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if let text = snapshot.page(pageIndex) {
                ScrollView {
                    Text(verbatim: text.isEmpty ? "(empty text)" : text)
                        .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }.frame(maxHeight: typeSize.isAccessibilitySize ? 440 : 300)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
                    .id(pageIndex)
            } else { Text("This preview could not preserve exact text bytes.").font(.caption).foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
    }

}
