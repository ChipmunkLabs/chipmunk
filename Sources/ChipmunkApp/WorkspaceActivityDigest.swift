import Foundation
import SwiftUI

/// A reviewed, immutable local snapshot; no prompts, responses, paths or
/// provider credentials are fetched as part of this action.
struct WorkspaceActivityDigestRequest: Identifiable {
    let id = UUID()
    let capturedAt: Date
    let rows: [WorkspaceActivityEntry]
    let chipThread: UUID
    let chipDraft: String
    let localRoute: String?

    @MainActor init(rows: [WorkspaceActivityEntry], at date: Date, model: ChatViewModel) {
        capturedAt = date
        self.rows = Array(rows.prefix(40))
        chipThread = model.chip.activeThreadID
        chipDraft = model.chip.draft
        localRoute = model.endpoint?.url.absoluteString
    }

    func text(selected: Set<String>) -> String? {
        let included = rows.filter { selected.contains($0.id) }
        guard !included.isEmpty, included.count == selected.count, included.count <= 40 else { return nil }
        func plain(_ value: String) -> String {
            let single = value.unicodeScalars.map {
                CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : String($0)
            }.joined()
            return String(single.prefix(140))
        }
        let entries = included.map { row in
            let stamp = row.date?.formatted(date: .abbreviated, time: .shortened) ?? "Live status at capture"
            return "- [\(row.category.rawValue)] \(plain(row.title)) · \(plain(row.detail)) · \(stamp)"
        }
        let body = (["# Workspace activity snapshot",
                     "Captured: " + capturedAt.formatted(date: .abbreviated, time: .shortened),
                     "Historical local metadata only; items may have changed. No tool action or approval is implied.", ""] + entries)
            .joined(separator: "\n")
        return body.utf8.count <= 24 * 1024 ? body : nil
    }

    func chipText(selected: Set<String>) -> String? {
        text(selected: selected).map {
            "Help me prioritize this reviewed snapshot. Distinguish observed status from assumptions, and do not claim to have taken action.\n\n" +
            ComposerReference.quoted(name: "Owner-selected local activity", content: $0)
        }
    }

    @MainActor func stage(selected: Set<String>, in model: ChatViewModel) -> Bool {
        guard !model.resetting, !model.changingProvider, !model.branchingChat, !model.isChipStreaming,
              !model.chip.loadFailed, model.chip.activeThreadID == chipThread,
              model.endpoint?.url.absoluteString == localRoute,
              model.chip.draft.utf8.elementsEqual(chipDraft.utf8),
              let insertion = chipText(selected: selected) else { return false }
        let joined = chipDraft + (chipDraft.isEmpty ? "" : "\n\n") + insertion
        guard joined.utf8.count <= 64 * 1024 else { return false }
        model.chip.draft = joined
        return true
    }
}

struct WorkspaceActivityDigestView: View {
    let request: WorkspaceActivityDigestRequest
    @ObservedObject var model: ChatViewModel
    let openChip: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<String>()
    @State private var issue: String?
    @State private var saved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            SheetHeading(icon: "list.bullet.clipboard", title: "Review activity snapshot",
                         detail: "Choose what to include. No action runs.")
            Text("Only the displayed local status, title and time are collected. This snapshot remains historical, even if a task changes. Select only the records you want to copy, save, or include in a local Chip draft.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Select review, attention and unread") {
                    selected = Set(request.rows.filter { $0.category == .review || $0.category == .attention ||
                        $0.category == .unread || $0.isUnread }.map(\.id)); saved = false
                }.buttonStyle(ActionStyle(.secondary, compact: true))
                Button("Clear") { selected = []; saved = false }.buttonStyle(ActionStyle(.quiet, compact: true))
                Spacer()
                Text("\(selected.count) selected").font(.caption).foregroundStyle(Color.readableSecondary)
            }
            HStack(alignment: .top, spacing: 12) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(request.rows) { row in
                            Toggle(isOn: Binding(get: { selected.contains(row.id) }, set: { on in
                                if on { selected.insert(row.id) } else { selected.remove(row.id) }
                                saved = false; issue = nil
                            })) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: row.title).font(.callout.weight(.medium)).lineLimit(2)
                                    Text(verbatim: row.detail).font(.caption).foregroundStyle(Color.readableSecondary).lineLimit(2)
                                }
                            }.toggleStyle(.checkbox)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(width: 255, height: 250)
                Divider().frame(height: 250)
                ScrollView {
                    if let text = request.text(selected: selected) {
                        Text(verbatim: text).textSelection(.enabled).font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text("Select records to preview the exact snapshot.")
                            .foregroundStyle(Color.readableSecondary).font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.frame(height: 250)
            }
            if let issue { Text(issue).font(.callout).foregroundStyle(Color.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Copy") { if let text = request.text(selected: selected) { _ = MessageClipboard.copy(text) } }
                    .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(request.text(selected: selected) == nil)
                Button(saved ? "Saved" : "Save in Artifacts") {
                    guard let text = request.text(selected: selected), !saved, model.canReset else { return }
                    model.artifacts.flush()
                    guard !model.artifacts.unsaved, model.artifacts.create(title: "Activity snapshot", body: text,
                          label: "Reviewed activity") != nil else {
                        issue = "Couldn't create the activity artifact."; return
                    }
                    model.artifacts.flush(); saved = true
                    if model.artifacts.unsaved { issue = "Artifact is in memory but saving failed. Open Artifacts to retry storage." }
                }.buttonStyle(ActionStyle(.secondary, compact: true))
                    .disabled(saved || request.text(selected: selected) == nil || !model.canReset)
                Button("Prepare Chip draft") {
                    guard request.stage(selected: selected, in: model) else {
                        issue = "The Chip thread, draft or local route changed, or the draft is too large. Reopen the preview."; return
                    }
                    dismiss(); openChip()
                }.buttonStyle(ActionStyle(.primary, compact: true))
                    .disabled(request.chipText(selected: selected) == nil)
            }
            Text("Preparing a Chip draft appends the reviewed snapshot as quoted text with an editable prioritization request. It does not send.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
        }.padding(22).frame(width: 710)
    }
}
