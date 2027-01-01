import SwiftUI

/// Explicit owner selection: current local Artifact body excerpts and
/// completed replies from this team room only. No automatic file access,
/// plugin request, private-room traversal or model call.
struct MiniEvidenceBundleView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var team: MiniChips
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""
    @State private var selected: Choice?
    @State private var firstLine = "1"
    @State private var lines = "40"
    @State private var preview: MiniEvidenceEntry?
    @State private var issue: String?

    private struct Choice: Identifiable, Equatable {
        enum Kind: Equatable { case artifact(UUID), reply(UUID, UUID) }
        let id: String
        let title: String
        let detail: String
        let kind: Kind
    }
    private var current: Bool {
        team.direct == nil && team.workingRoom == nil && !team.loadFailed && !model.isGenerating
    }
    private var artifactChoices: [Choice] {
        model.artifacts.items.map { artifact in
            Choice(id: "artifact-" + artifact.id.uuidString, title: artifact.displayTitle,
                  detail: artifact.kind.rawValue + " · revision " + String(artifact.revisionNumber), kind: .artifact(artifact.id))
        }.filter(matchesFilter).prefix(100).map { $0 }
    }
    private var replyChoices: [Choice] {
        guard team.direct == nil else { return [] }
        return team.assignments.reversed().flatMap { task in
            task.turns.filter { $0.state == .complete }.map { turn in
                Choice(id: task.id.uuidString + "-" + turn.id.uuidString, title: "@" + turn.name,
                       detail: String(task.prompt.prefix(70)), kind: .reply(task.id, turn.id))
            }
        }.filter(matchesFilter).prefix(100).map { $0 }
    }
    private func matchesFilter(_ choice: Choice) -> Bool {
        filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            choice.title.localizedStandardContains(filter) || choice.detail.localizedStandardContains(filter)
    }
    private var exactPreviewCurrent: Bool {
        guard current, let preview else { return false }
        return preview.matchesCurrent(artifacts: model.artifacts.items, teamTasks: team.assignments)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SheetHeading(icon: "doc.on.doc", title: "Select evidence for the team",
                         detail: "Only explicitly selected local excerpts")
            Text("Choose exact excerpts from durably saved local Artifact bodies or completed replies in this team room. Save pending Artifact edits before preview. No linked sources, file access, other private rooms or plugin calls are included. The next independent review will require a separate exact call approval.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 12) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("Filter source names", text: $filter).workspaceField()
                        Text("Local Artifacts").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        if artifactChoices.isEmpty { Text("No matching Artifacts.").font(.caption).foregroundStyle(.secondary) }
                        ForEach(artifactChoices) { choice in row(choice) }
                        Divider()
                        Text("Completed team replies").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        if replyChoices.isEmpty { Text("No completed replies in this room.").font(.caption).foregroundStyle(.secondary) }
                        ForEach(replyChoices) { choice in row(choice) }
                        Text("Up to 100 matching entries per type; filter names to narrow. No incomplete or private-room replies.").font(.caption2).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(width: 246)
                Divider()
                VStack(alignment: .leading, spacing: 7) {
                    if let selected {
                        Text(verbatim: selected.title).font(.headline)
                        HStack {
                            TextField("First line", text: $firstLine).workspaceField()
                            TextField("Lines (up to 40)", text: $lines).workspaceField()
                            Button("Preview exact excerpt") { makePreview() }.buttonStyle(ActionStyle(.quiet)).disabled(!current)
                        }
                        Text("Up to 4 KB per excerpt. If the selected line range is larger, only the previewed text is attached. Attach rechecks the exact saved source version.").font(.caption).foregroundStyle(.secondary)
                        if let preview {
                            ScrollView { MiniEvidencePreviewList(entries: [preview]) }.frame(maxHeight: .infinity)
                            Button("Attach exact shown excerpt") { attach() }.buttonStyle(ActionStyle(.primary))
                                .disabled(!exactPreviewCurrent || team.draftEvidence.count >= MiniEvidenceEntry.capacity)
                            if !exactPreviewCurrent { Text("The source or room changed; preview it again.").font(.caption).foregroundStyle(.orange) }
                        } else {
                            Text("Preview the exact source range before attaching it.").font(.callout).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        Text("Select an Artifact or completed team reply to inspect.").font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }.frame(maxHeight: .infinity)
            Divider()
            Text("Selected for next independent review · \(team.draftEvidence.count)/\(MiniEvidenceEntry.capacity) excerpts")
                .font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(team.draftEvidence) { entry in
                        HStack {
                            Text(verbatim: entry.label).font(.callout).lineLimit(1)
                            Text("· " + String(entry.excerpt.utf8.count) + " bytes").font(.caption).foregroundStyle(.secondary)
                            if !entry.matchesCurrent(artifacts: model.artifacts.items, teamTasks: team.assignments) {
                                Text("Changed").font(.caption).foregroundStyle(.orange)
                            }
                            Spacer()
                            Button("Remove") {
                                do { try team.removeDraftEvidence(entry.id); issue = nil }
                                catch { issue = error.localizedDescription }
                            }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!current)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 96)
            if let issue { Text(issue).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer(); Button("Done") { dismiss() }.buttonStyle(ActionStyle(.primary))
            }
        }.padding(20).frame(width: 770, height: 670)
            .onChange(of: firstLine) { _ in preview = nil }
            .onChange(of: lines) { _ in preview = nil }
            .onChange(of: team.roomID) { _ in selected = nil; preview = nil }
    }

    private func row(_ choice: Choice) -> some View {
        Button {
            selected = choice; firstLine = "1"; lines = "40"; preview = nil; issue = nil
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: choice.title).font(.callout.weight(.medium)).lineLimit(2)
                Text(verbatim: choice.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
                .background(selected == choice ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(.plain).disabled(!current)
    }

    private func makePreview() {
        do {
            guard current, let selected, let start = Int(firstLine), let count = Int(lines) else {
                throw MiniChipIssue("Choose exact numeric line bounds and a current local source.")
            }
            switch selected.kind {
            case .artifact(let id):
                guard let artifact = try model.artifacts.currentItemsForEvidence([id]).first else { throw MiniChipIssue("This exact saved Artifact was removed.") }
                preview = try MiniEvidenceEntry(artifact: artifact, firstLine: start, lines: count)
            case .reply(let taskID, let turnID):
                guard let task = team.assignments.first(where: { $0.id == taskID }),
                      let turn = task.turns.first(where: { $0.id == turnID && $0.state == .complete }) else {
                    throw MiniChipIssue("This completed reply is no longer available in the current team room.")
                }
                preview = try MiniEvidenceEntry(teamTask: task, turn: turn, firstLine: start, lines: count)
            }
            issue = nil
        } catch { preview = nil; issue = error.localizedDescription }
    }
    private func attach() {
        do {
            guard exactPreviewCurrent, let preview else { throw MiniChipIssue("Review the current exact excerpt again.") }
            try team.addDraftEvidence(preview, using: model)
            self.preview = nil; issue = nil
        } catch { issue = error.localizedDescription }
    }
}
