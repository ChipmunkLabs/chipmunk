import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ChipmunkCore

/// Local owner inspection of quarantined reply bytes. The sheet offers no
/// restore, retry or attach action; even a decoded parent is never used.
struct ReplyRecoveryInspector: View {
    @ObservedObject var model: ChatViewModel
    var changed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspaceTheme) private var theme
    @State private var inventory: ReplyRecoveryInventory?
    @State private var selected: ReplyRecoveryItem?
    @State private var preview: ReplyRecoveryPreview?
    @State private var issue: String?
    @State private var status: String?
    @State private var operation: UUID?
    @State private var confirmingDeletion = false
    @State private var pendingDeletion: ReplyRecoveryItem?

    private var busy: Bool { operation != nil }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Label("Reply Recovery", systemImage: "clock.arrow.circlepath")
                        .font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text("These private checkpoints could not be safely connected to an exact saved prompt. Nothing here is a restored message or a request to run the model again.")
                        .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("Done") { dismiss() }.buttonStyle(ActionStyle(.secondary, compact: true)).keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    inventoryCard
                    if let selected { selectedCard(selected) }
                    if let issue { Label(issue, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(Color.warmAccent).fixedSize(horizontal: false, vertical: true) }
                    if let status { Text(status).font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: .infinity)
        }.padding(20).frame(width: 620, height: 640)
            .background(WorkspaceBackground())
            .task { refresh() }
            .onDisappear { operation = nil; preview = nil; selected = nil; pendingDeletion = nil }
            .confirmationDialog("Permanently delete this retained checkpoint?", isPresented: $confirmingDeletion, titleVisibility: .visible) {
                Button("Delete selected checkpoint", role: .destructive) {
                    if let pendingDeletion { deleteSelected(pendingDeletion) }
                    pendingDeletion = nil
                }
                Button("Cancel", role: .cancel) { pendingDeletion = nil }
            } message: {
                if let selected = pendingDeletion {
                    Text("Only the exact selected record from \(selected.modifiedAt.formatted(date: .abbreviated, time: .shortened)) (\(size(selected.bytes))) will be removed. No chat, live reply, other recovery record or external file is changed.")
                }
            }
    }

    private var inventoryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Retained checkpoints").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(busy)
            }
            if let inventory {
                if inventory.items.isEmpty {
                    Text("No safely inspectable quarantined reply checkpoints.")
                        .font(.callout).foregroundStyle(Color.readableSecondary)
                } else {
                    Text("Showing \(inventory.items.count) of \(inventory.total). Select one before revealing its text.")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                    ForEach(Array(inventory.items.enumerated()), id: \.element.id) { index, item in
                        Button {
                            selected = item; preview = nil; issue = nil; status = nil
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Image(systemName: selected?.id == item.id ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected?.id == item.id ? theme.color : Color.readableSecondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Checkpoint \(index + 1)").font(.callout.weight(.medium))
                                    Text(item.modifiedAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(Color.readableSecondary)
                                }
                                Spacer(minLength: 5)
                                Text(size(item.bytes)).font(.caption.monospacedDigit()).foregroundStyle(Color.readableSecondary)
                            }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
                                .background(selected?.id == item.id ? theme.color.opacity(0.09) : Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(busy)
                            .accessibilityAddTraits(selected?.id == item.id ? .isSelected : [])
                    }
                }
                if inventory.skippedUnsafe > 0 {
                    Text("\(inventory.skippedUnsafe) linked, duplicate or unsafe entries were left untouched and cannot be inspected here.")
                        .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                }
            } else if busy { ProgressView("Finding retained checkpoints…").controlSize(.small) }
            else { Text("Recovery metadata is unavailable. Refresh to try again.").font(.callout).foregroundStyle(Color.readableSecondary) }
        }.padding(13).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
    }

    private func selectedCard(_ item: ReplyRecoveryItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Selected checkpoint").font(.headline).accessibilityAddTraits(.isHeader)
            Text("\(item.modifiedAt.formatted(date: .abbreviated, time: .shortened)) · \(size(item.bytes))")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            Text("The original bytes may contain private reply text. Export only to a place you trust. This does not resume or attach anything.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button { inspect(item) } label: { Label("Reveal text", systemImage: "eye") }
                    .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(busy)
                Button { export(item) } label: { Label("Export original…", systemImage: "square.and.arrow.up") }
                    .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(busy)
                Spacer(minLength: 0)
                Button("Delete…", role: .destructive) { pendingDeletion = item; confirmingDeletion = true }
                    .buttonStyle(ActionStyle(.danger, compact: true)).disabled(busy)
            }
            if let preview, preview.item == item {
                Label(preview.format.rawValue, systemImage: "doc.text")
                    .font(.subheadline.weight(.semibold))
                if let text = preview.text {
                    Text(preview.truncated ? "Unassociated excerpt (bounded preview, not the full retained text)." : "Unassociated retained text. Its original prompt is not confirmed.")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                    ScrollView {
                        Text(verbatim: text.isEmpty ? "No visible reply text" : text).textSelection(.enabled)
                            .font(.system(.callout, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(9)
                    }.frame(maxHeight: 230)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    Button { copy(preview) } label: {
                        Label(preview.truncated ? "Copy visible excerpt" : "Copy retained text", systemImage: "doc.on.doc")
                    }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(busy || text.isEmpty)
                } else {
                    Text("The app cannot safely decode this checkpoint. You can keep it, export its exact original bytes, or delete this selected record. No guessed text is shown.")
                        .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.padding(13).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
    }

    private func refresh() {
        guard !busy else { return }
        let token = UUID(); operation = token; issue = nil; preview = nil; selected = nil
        Task { @MainActor in
            defer { if operation == token { operation = nil } }
            do {
                let result = try await model.replyRecoveryInventory()
                guard operation == token else { return }
                inventory = result
            } catch { if operation == token { inventory = nil; issue = error.localizedDescription } }
        }
    }

    private func inspect(_ item: ReplyRecoveryItem) {
        guard !busy, selected == item else { return }
        let token = UUID(); operation = token; issue = nil; status = nil; preview = nil
        Task { @MainActor in
            defer { if operation == token { operation = nil } }
            do {
                let result = try await model.previewReplyRecovery(item)
                guard operation == token, selected == item else { return }
                preview = result
            } catch { if operation == token { issue = error.localizedDescription } }
        }
    }

    private func copy(_ value: ReplyRecoveryPreview) {
        guard !busy, selected == value.item, preview == value else { return }
        let token = UUID(); operation = token; issue = nil; status = nil
        Task { @MainActor in
            defer { if operation == token { operation = nil } }
            do {
                let text = try await model.copyReplyRecoveryPreview(value)
                guard operation == token, selected == value.item, preview == value else { return }
                NSPasteboard.general.clearContents()
                guard NSPasteboard.general.setString(text, forType: .string) else {
                    issue = "The local clipboard could not be updated."; return
                }
                status = value.truncated ? "Visible excerpt copied to the clipboard. No chat was changed." : "Retained text copied to the clipboard. No chat was changed."
            } catch { if operation == token { issue = error.localizedDescription; preview = nil } }
        }
    }

    private func export(_ item: ReplyRecoveryItem) {
        guard !busy, selected == item else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Chipmunk-retained-reply.checkpoint"
        panel.allowedContentTypes = [.data]
        panel.canCreateDirectories = true
        panel.message = "Export the selected original private checkpoint to a new file. Existing files are never replaced."
        let token = UUID(); operation = token; issue = nil; status = nil
        panel.begin { response in
            Task { @MainActor in
                defer { if operation == token { operation = nil } }
                guard operation == token, selected == item, response == .OK, let destination = panel.url else { return }
                do {
                    try await model.exportReplyRecovery(item, to: destination)
                    if operation == token { status = "Exact original checkpoint exported." }
                } catch { if operation == token { issue = error.localizedDescription } }
            }
        }
    }

    private func deleteSelected(_ item: ReplyRecoveryItem) {
        guard !busy, selected == item else { return }
        let token = UUID(); operation = token; issue = nil; status = nil
        Task { @MainActor in
            defer { if operation == token { operation = nil } }
            do {
                try await model.deleteReplyRecovery(item)
                guard operation == token, selected == item else { return }
                selected = nil; preview = nil; changed()
                status = "Only the selected checkpoint was deleted."
                operation = nil; refresh()
            } catch { if operation == token { issue = error.localizedDescription; preview = nil } }
        }
    }

    private func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
