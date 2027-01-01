import SwiftUI
import ChipmunkCore

struct MiniChipsView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var team: MiniChips
    @AppStorage(WorkspaceReadingWidth.key) private var readingWidth = WorkspaceReadingWidth.standard
    let back: () -> Void
    let settings: () -> Void
    let plugins: () -> Void
    @State private var editing: MiniChip?
    @State private var planning = false
    @State private var showingPresets = false
    @State private var showingEvidence = false
    @State private var clearing = false
    @State private var removing = false
    @State private var problem: String?
    @State private var retryApproval: MiniRetryApproval?
    @State private var initialApproval: MiniInitialApproval?
    @State private var focused = false
    @Environment(\.runWorkspaceCommand) private var navigate

    private var canEdit: Bool { team.workingRoom == nil && !team.loadFailed }
    private var canAdd: Bool { canEdit && team.members.count < MiniChipArchive.maxMembers }
    private var canSend: Bool {
        canEdit && model.canPickModel && !model.models.isEmpty && !team.members.isEmpty
            && !team.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (team.direct != nil || team.draftEvidence.isEmpty || team.taskPlan != nil)
    }

    var body: some View {
        GeometryReader { frame in
            let compact = frame.size.width < 705
            HStack(spacing: 0) {
                if !compact {
                    roster.frame(width: 206)
                    Divider()
                }
                VStack(spacing: 0) {
                    header(compact: compact)
                    Divider()
                    if team.assignments.isEmpty {
                        welcome
                    } else {
                        MiniTranscript(team: team, canRetry: model.canPickModel && canEdit, retry: reviewRetry, savePacket: { task in
                            guard model.artifacts.create(title: Artifact.suggestedTitle(task.prompt),
                                body: task.resultPacket, label: "MiniChips task report") != nil else {
                                problem = "Could not save this task report in Artifacts."
                                return
                            }
                            navigate(.artifact)
                        }, save: { turn in
                            model.artifacts.create(title: Artifact.suggestedTitle(turn.text), body: turn.text, label: "From \(turn.name)")
                            navigate(.artifact)
                        }, useInCode: { turn in
                            guard model.projectActions.stage(turn) else {
                                problem = "Finish or clear the previous suggestion in Code first."
                                return
                            }
                            navigate(.code)
                        }) {
                            turn, member in
                            team.followUp(on: turn, with: member)
                            focused = true
                        }
                            .id(team.roomID)
                    }
                    composer
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sheet(isPresented: $showingEvidence) { MiniEvidenceBundleView(model: model, team: team) }
        .sheet(isPresented: $showingPresets) { MiniTaskPresetsView(team: team, model: model) }
        .sheet(isPresented: $planning) {
            MiniTaskPlanEditor(members: team.members, existing: team.taskPlan, allowsParallel: model.endpoint?.isOnDevice == false, apply: team.configurePlan)
        }
        .sheet(item: $initialApproval) { approval in
            MiniInitialReviewView(approval: approval) { preview in
                try team.send(using: model, useStructuredPlan: true, reviewedInitial: preview)
            }
        }
        .sheet(item: $retryApproval) { approval in
            MiniRetryReviewView(approval: approval) { preview in
                try team.send(using: model, retry: true, useStructuredPlan: true, reviewedRetry: preview)
            }
        }
        .sheet(item: $editing) { member in
            MiniChipEditor(model: model, team: team, member: member)
        }
        .confirmationDialog("Clear \(team.direct?.name ?? "the team room")?", isPresented: $clearing,
                            titleVisibility: .visible) {
            Button("Clear conversation", role: .destructive) { team.clearRoom() }
        } message: { Text("This removes the messages and draft in this conversation only.") }
        .confirmationDialog("Remove \(team.direct?.name ?? "MiniChip")?", isPresented: $removing,
                            titleVisibility: .visible) {
            Button("Remove MiniChip", role: .destructive) { team.clearRoom(removeMember: true) }
        } message: {
            Text("This deletes their profile and private messages. Their existing team replies stay in the room.")
        }
        .onChange(of: team.roomID) { _ in
            problem = nil
            clearing = false
            retryApproval = nil
            initialApproval = nil
            removing = false
            focused = true
        }
        .onChange(of: team.draft) { _ in problem = nil }
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private var roster: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("MiniChips").font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { editing = MiniChip() } label: {
                    Image(systemName: "plus").frame(width: 28, height: 28)
                }
                .buttonStyle(WorkspaceButtonStyle()).disabled(!canAdd)
                .accessibilityLabel("New MiniChip").help("New MiniChip")
            }
            .padding(.leading, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    roomButton(nil)
                    Text("Direct messages").font(.callout.weight(.medium))
                        .foregroundStyle(Color.readableSecondary)
                        .padding(.horizontal, 8).padding(.top, 17).padding(.bottom, 5)
                    ForEach(team.members) { member in
                        roomButton(member)
                            .contextMenu {
                                Button("Edit \(member.name)…") { editing = member }.disabled(!canEdit)
                            }
                    }
                }
            }
            BackToChat(action: back).foregroundStyle(Color.readableSecondary)
        }
        .padding(.horizontal, 10).padding(.vertical, 12)
        .background(Color.primary.opacity(0.017))
    }

    private func roomButton(_ member: MiniChip?) -> some View {
        let id = member?.id ?? MiniChipArchive.teamID
        let selected = team.roomID == id
        return Button { team.select(id) } label: {
            HStack(spacing: 11) {
                if let member {
                    MiniChipPortrait(badge: member.badge, size: 33)
                } else {
                    MiniChipsIcon(size: 19).frame(width: 33, height: 33)
                        .background(Color.primary.opacity(0.07), in: Circle())
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(member?.name ?? "Team room").fontWeight(.medium)
                    Text(member?.active == false ? "Paused" : member?.role ?? "\(team.members.count) MiniChips")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                    if let member {
                        let modelID = member.model(fallback: model.selectedModel)
                        if !modelID.isEmpty {
                            Text(verbatim: modelID).font(.caption).foregroundStyle(Color.readableSecondary)
                                .truncationMode(.middle).help(modelID)
                        }
                    }
                }.lineLimit(1)
                Spacer(minLength: 0)
                if team.workingRoom == id { ProgressView().controlSize(.small) }
            }
            .padding(8).background(Color.primary.opacity(selected ? 0.075 : 0),
                                   in: RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(WorkspaceButtonStyle(radius: 11))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: 10) {
            if compact {
                Menu {
                    Button("Team room") { team.select(MiniChipArchive.teamID) }
                    ForEach(team.members) { member in
                        Button("\(member.name) · \(member.role)") { team.select(member.id) }
                    }
                    Divider()
                    Button("New MiniChip…") { editing = MiniChip() }.disabled(!canAdd)
                if team.direct == nil {
                    Button("Saved team plans…") { showingPresets = true }.disabled(!canEdit)
                    Button("Select evidence…") { showingEvidence = true }.disabled(!canEdit)
                }
                } label: {
                    MiniChipsIcon().frame(width: 30, height: 30)
                }
                .menuStyle(.button).buttonStyle(WorkspaceButtonStyle()).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Choose a MiniChips conversation")
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(team.direct?.name ?? "Team room").font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                if let member = team.direct {
                    let name = member.model(fallback: model.selectedModel)
                    Text("\(member.role) · \(name.isEmpty ? "No model" : name)")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                } else {
                    Text(team.members.map { $0.name }.joined(separator: "  ·  "))
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                }
            }.lineLimit(1)
            Spacer(minLength: 4)
            if team.direct == nil {
                Button { planning = true } label: {
                    Label("Team review", systemImage: "person.2.wave.2")
                }.buttonStyle(WorkspaceButtonStyle()).disabled(!canEdit || team.members.filter(\.active).count < 2)
                .help("Choose independent contributors and an optional synthesizer")
            }
            if let member = team.direct {
                Button { editing = member } label: { Image(systemName: "slider.horizontal.3").frame(width: 30, height: 30) }
                    .buttonStyle(WorkspaceButtonStyle()).disabled(!canEdit)
                    .accessibilityLabel("Edit \(member.name)").help("Edit MiniChip")
            }
            Menu {
                Button("New MiniChip…") { editing = MiniChip() }.disabled(!canAdd)
                if team.pendingHandoff {
                    Toggle(team.parallelActive ? "Pause after this batch" : "Pause after this reply", isOn: $team.pauseAfterTurn)
                }
                Button("Local API Settings…", action: settings)
                Divider()
                Button("Clear conversation…", role: .destructive) { clearing = true }
                    .disabled(!canEdit || (team.assignments.isEmpty && team.draft.isEmpty))
                if team.direct != nil {
                    Button("Remove MiniChip…", role: .destructive) { removing = true }.disabled(!canEdit)
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 17)).frame(width: 30, height: 30)
            }
            .menuStyle(.button).buttonStyle(WorkspaceButtonStyle()).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("MiniChips options")
            if compact {
                Button(action: back) { Image(systemName: "xmark").frame(width: 28, height: 28) }
                    .keyboardShortcut(.cancelAction).buttonStyle(WorkspaceButtonStyle())
                    .accessibilityLabel("Back to chat")
            }
        }
        .padding(.horizontal, 16).frame(height: 62)
    }

    private var welcome: some View {
        let direct = team.direct
        let visible = direct.map { [$0] } ?? Array(team.members.prefix(3))
        return VStack(spacing: 15) {
            if team.members.isEmpty {
                MiniChipsIcon(size: 42)
                Text("Build your team").font(.title.weight(.semibold))
                Button("New MiniChip") { editing = MiniChip() }.disabled(!canAdd)
            } else {
                HStack(spacing: -6) {
                    ForEach(visible) { member in
                        MiniChipPortrait(badge: member.badge, size: 82,
                                         facingRight: visible.count > 1 ? member.id == visible.first?.id : nil)
                    }
                }.padding(.bottom, 3)
                Text(direct.map { "Message \($0.name)" } ?? "Meet your MiniChips")
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                Text(direct.map { $0.instructions.isEmpty ? $0.role : $0.instructions } ??
                     "Give the team a task, or @mention teammates in the order you want them to work.")
                    .font(.system(size: 14)).foregroundStyle(Color.readableSecondary)
                    .frame(maxWidth: 370).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                if direct == nil {
                    HStack(spacing: 8) {
                        ForEach(visible) { member in
                            Button { mention(member.name) } label: {
                                Text("@\(member.name)").lineLimit(1).padding(.horizontal, 12).frame(height: 29)
                                    .background(Color.primary.opacity(0.05), in: Capsule())
                            }
                            .buttonStyle(WorkspaceButtonStyle(radius: 15))
                        }
                    }.padding(.top, 4)
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var composer: some View {
        VStack(spacing: 10) {
            if let issue = team.storageIssue ?? problem {
                Text(issue).font(.callout).foregroundStyle(Color.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let working = team.workingRoom {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(team.activeTurns.count > 1 ? "\(team.activeTurns.count) MiniChips working" : team.activeTurn.map { "\($0.name) is working" } ?? "Preparing task").lineLimit(1)
                    if working != team.roomID {
                        Button("Show task") { team.select(working) }.buttonStyle(.link)
                    }
                }.font(.callout).foregroundStyle(Color.readableSecondary)
            } else if model.isGenerating {
                Text("Waiting for the current reply to finish").font(.callout).foregroundStyle(.secondary)
            } else if model.models.isEmpty || model.endpoint == nil {
                Button("Connect a local model", action: settings).buttonStyle(.link)
            }
            if let plan = team.taskPlan {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Independent review · \(plan.orderedIDs.count) turns · \(plan.executionLabel)").font(.callout.weight(.semibold))
                        if let preset = team.loadedTaskPreset {
                            Text("Saved plan: " + preset.title + " · exact original roles and route required")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text(plan.contributors.map { id in team.members.first { $0.id == id }?.name ?? "Removed" }.joined(separator: " → ") +
                             (plan.synthesizer.map { id in " → Synthesis: " + (team.members.first { $0.id == id }?.name ?? "Removed") } ?? ""))
                            .font(.caption).foregroundStyle(Color.readableSecondary)
                        Text("@mentions won't change this plan.").font(.caption).foregroundStyle(Color.readableSecondary)
                    }
                    Spacer()
                    Button("Edit") { planning = true }.buttonStyle(.link).disabled(!canEdit)
                    Button { try? team.configurePlan(nil) } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).disabled(!canEdit).accessibilityLabel("Clear team review plan")
                }
            }
            if team.direct == nil && (team.taskPlan != nil || !team.draftEvidence.isEmpty) {
                HStack {
                    Text("Selected evidence: " + String(team.draftEvidence.count) + "/" + String(MiniEvidenceEntry.capacity))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Review evidence…") { showingEvidence = true }.buttonStyle(.link).disabled(!canEdit)
                }
                if team.taskPlan == nil && !team.draftEvidence.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Text("Selected evidence requires an independent team review. It cannot enter an ordinary handoff.")
                            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("Configure team review") { planning = true }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!canEdit)
                    }
                }
            }
            if let reference = team.reference {
                HStack(spacing: 10) {
                    MiniQuote(reference: reference)
                    Spacer(minLength: 0)
                    Button { team.clearReference() } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).accessibilityLabel("Remove quoted reply")
                }
            }
            WorkspaceComposer(model: model, text: $team.draft, focused: $focused, team: true,
                              placeholder: team.direct.map { "Message \($0.name)" } ?? "Give your team a task",
                              canSend: canSend, generating: team.workingRoom != nil, managePlugins: plugins,
                              send: { send() }, stop: { model.stopWorkspaceTask(for: .miniChips) })
                .id(team.roomID).zIndex(1)
            Label {
                Text(team.direct == nil ? "Shared with the team · Saved on this Mac" : "Private conversation · Saved on this Mac")
            } icon: {
                if team.direct == nil { MiniChipsIcon(size: 13) } else { Image(systemName: "lock") }
            }
            .font(.caption).foregroundStyle(Color.readableSecondary)
        }
        .frame(maxWidth: readingWidth.teamColumn).padding(.horizontal, 22).padding(.vertical, 14).layoutPriority(1)
    }

    private func mention(_ name: String) {
        team.draft += (team.draft.isEmpty || team.draft.last?.isWhitespace == true ? "" : " ") + "@\(name) "
        focused = true
    }

    private func reviewRetry() {
        problem = nil
        do { retryApproval = try team.prepareRetry(using: model) }
        catch { problem = error.localizedDescription }
    }

    private func send() {
        guard canSend else { return }
        problem = nil
        do {
            if team.taskPlan != nil { initialApproval = try team.prepareInitialReview(using: model) }
            else { try team.send(using: model, useStructuredPlan: true) }
        }
        catch { problem = error.localizedDescription }
        focused = true
    }
}
