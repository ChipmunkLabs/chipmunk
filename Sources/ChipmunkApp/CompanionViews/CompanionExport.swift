import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// A reviewed immutable text selection, not a remote command, attachment
/// download, whole-workspace export, or capability. Intentionally never
/// append IDs, host paths, credentials, or unseen blocks to the shared text.
struct CompanionExportSnapshot: Identifiable, Equatable {
    enum Kind: String, Equatable {
        case message = "Chat message"
        case reply = "Assistant reply"
        case artifact = "Artifact text"
        case version = "Artifact version"
        case result = "Completed result"
    }

    enum Availability: Equatable {
        case current
        case lastKnown
        case changed
        case unavailable

        var mayExport: Bool { self != .unavailable }
    }

    let id = UUID()
    let ref: SyncRef
    let revision: String
    let blockID: String
    let kind: Kind
    let title: String
    let text: String
    let viewedAt: Date
    let cachedAt: Date?
    let wasOffline: Bool

    /// An older compatible host may omit the partial bit on its bounded
    /// excerpts. The exact truncation sentinel is an additional conservative
    /// guard; don't label that excerpt as a complete export.
    private static func eligible(_ document: SyncDocument, blockID: String) -> (SyncBlock, Kind)? {
        guard !document.revision.isEmpty, !document.entry.flags.contains(.partial) else { return nil }
        let matches = document.blocks.filter { $0.id == blockID }
        guard matches.count == 1, let block = matches.first,
              !block.flags.contains(.partial), !block.flags.contains(.running),
              !block.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !block.text.hasSuffix("\n[Excerpt truncated; open on Mac for full text.]") else { return nil }

        switch document.ref.area {
        case .chats, .chip, .miniChips:
            if block.kind == .user { return (block, .message) }
            if block.kind == .assistant { return (block, .reply) }
        case .artifacts:
            if block.kind == .body, document.completeEditableBody == block.text { return (block, .artifact) }
            if block.kind == .version { return (block, .version) }
        case .inbox:
            // Both markers come from the host's ScheduleRun.State. Older
            // compatible hosts can omit the partial flag on failed output.
            if block.kind == .output, document.entry.subtitle == "Completed", block.title == "Completed",
               !document.entry.flags.contains(.running), !document.entry.flags.contains(.failed) {
                return (block, .result)
            }
        default: break
        }
        return nil
    }

    static func canReview(document: SyncDocument, blockID: String) -> Bool {
        eligible(document, blockID: blockID) != nil
    }

    static func capture(document: SyncDocument, blockID: String, online: Bool,
                        cachedAt: Date?, at now: Date = Date()) -> Self? {
        guard let (block, kind) = eligible(document, blockID: blockID) else { return nil }
        return Self(ref: document.ref, revision: document.revision, blockID: block.id, kind: kind,
                    title: document.entry.title, text: block.text, viewedAt: now, cachedAt: cachedAt,
                    wasOffline: !online)
    }

    /// Readback export only: the currently visible pairing must still own
    /// the same item and a complete block. A changed version never silently
    /// swaps the selected snapshot for newly received content.
    func availability(connected: Bool, online: Bool, current: SyncDocument?, currentCachedAt: Date?) -> Availability {
        guard connected, let current, current.ref == ref,
              let (block, kind) = Self.eligible(current, blockID: blockID), kind == self.kind else { return .unavailable }
        if current.revision != revision || block.text != text { return .changed }
        if wasOffline || cachedAt != nil || currentCachedAt != nil || !online { return .lastKnown }
        return .current
    }
}

struct CompanionExportButton: View {
    let action: () -> Void
    var inheritsColor = false

    var body: some View {
        Button(action: action) {
            Group {
                if inheritsColor { Label("Review export", systemImage: "square.and.arrow.up") }
                else { Label("Review export", systemImage: "square.and.arrow.up").foregroundStyle(Color.companionAccent) }
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 4).frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Preview this exact complete text before copying or sharing")
        .accessibilityIdentifier("companion-review-export")
    }
}

struct CompanionExportReview: View {
    let snapshot: CompanionExportSnapshot
    @ObservedObject var client: WorkspaceClient
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var copied = false

    private var availability: CompanionExportSnapshot.Availability {
        snapshot.availability(connected: client.connected, online: client.online,
                              current: client.document, currentCachedAt: client.documentCachedAt)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(snapshot.kind.rawValue).font(.caption.weight(.medium))
                            .foregroundStyle(Color.companionAccent)
                        Text(verbatim: snapshot.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text("Only the exact text below is shared. Nothing from other messages, host details or file attachments is added. Anything inside this text is shared as shown.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    status
                    if availability.mayExport {
                        Text(verbatim: snapshot.text)
                            .font(.body).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .companionCard()
                            .accessibilityIdentifier("reviewed-export-text")
                    } else {
                        CompanionEmpty(symbol: "lock.shield", title: "Text no longer available",
                                       hint: "Close this preview and reopen the item through its current pairing.")
                    }
                }.companionPage()
            }
            .background(Color.companionPaper.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) { controls }
            .companionTitle("Review export")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .companionSensitiveSheetCover()
    }

    @ViewBuilder private var status: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch availability {
            case .current:
                Label("Selected from the current Mac view", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            case .lastKnown:
                Label("Previously viewed copy · Not verified as current", systemImage: "clock")
                    .foregroundStyle(Color.companionAccent)
                if let date = snapshot.cachedAt ?? client.documentCachedAt ?? client.lastHostResponse {
                    Text("Last known copy: \(date.formatted())").foregroundStyle(.secondary)
                }
            case .changed:
                Label("The Mac item changed after this selection", systemImage: "clock.arrow.circlepath")
                    .foregroundStyle(Color.companionAccent)
                Text("This is the exact earlier text selected at \(snapshot.viewedAt.formatted()). Close the preview to select current text instead.")
                    .foregroundStyle(.secondary)
                if let date = snapshot.cachedAt {
                    Text("Original cached view: \(date.formatted())").foregroundStyle(.secondary)
                }
            case .unavailable:
                Label("Selected item no longer available through this pairing", systemImage: "lock")
                    .foregroundStyle(.secondary)
            }
        }.font(.callout).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("reviewed-export-status")
    }

    private var controls: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 9)) : AnyLayout(HStackLayout(spacing: 9))
        return VStack(alignment: .leading, spacing: 8) {
            if availability.mayExport {
                Text("Choose the recipient or app yourself in the system share sheet. Chipmunk does not send anything automatically.")
                    .font(.caption).foregroundStyle(.secondary)
                layout {
                    Button {
                        guard availability.mayExport else { return }
                        #if os(iOS)
                        // Explicit local copy; no Handoff/Universal Clipboard.
                        UIPasteboard.general.setObjects([snapshot.text as NSString], localOnly: true, expirationDate: nil)
                        #else
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(snapshot.text, forType: .string)
                        #endif
                        copied = true
                    } label: {
                        Label(copied ? "Copied" : "Copy text", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(.bordered)
                        .accessibilityIdentifier("review-export-copy")
                    ShareLink(item: snapshot.text) {
                        Label("Share text…", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("review-export-share")
                }
                #if os(iOS)
                Text("Copy puts the text on this iPhone's local clipboard. Share uses the system's chosen destination.")
                    .font(.caption2).foregroundStyle(.secondary)
                #endif
            } else {
                Button("Close preview") { dismiss() }
                    .buttonStyle(.bordered).frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
    }
}
