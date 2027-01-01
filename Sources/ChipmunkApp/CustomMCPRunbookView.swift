import SwiftUI

/// A saved sequence of manually reviewed MCP calls. This UI never issues a
/// network request while creating a runbook, enabling a profile or opening
/// its first step. The only call dispatch goes through registry.confirm.
struct CustomMCPRunbookManager: View {
    @ObservedObject var registry: CustomMCPRegistry
    let scope: CustomMCPScope
    let origin: CustomMCPResultOrigin?
    let onStart: (UUID) -> Void
    @State private var name = ""
    @State private var steps: [UUID] = []
    @State private var problem: String?
    @State private var deleting: CustomMCPRunbook?
    @State private var expanded = false

    private var scopedProfiles: [CustomMCPProfile] { registry.profiles.filter { $0.scope == scope } }
    private var saved: [CustomMCPRunbook] { registry.runbooks.filter { $0.scope == scope } }
    private func profile(_ id: UUID) -> CustomMCPProfile? { scopedProfiles.first { $0.id == id } }

    var body: some View {
        DisclosureGroup("Tool runbooks · \(saved.count)", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Save an ordered sequence of 2–8 profile templates in this scope. Every step gets its own fresh review and explicit approval; tool output never becomes another call’s arguments automatically. A stop or restart never resumes a runbook.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                ForEach(saved) { recipe in recipeCard(recipe) }
                if saved.isEmpty {
                    Text("No runbooks saved in this scope.").font(.callout).foregroundStyle(Color.readableSecondary)
                }
                Divider()
                Text("New runbook").font(.headline)
                TextField("e.g. Check issue then verify update", text: $name).workspaceField()
                if !steps.isEmpty {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, id in
                        HStack(spacing: 8) {
                            Text("\(index + 1).").font(.caption.monospacedDigit()).foregroundStyle(Color.readableSecondary)
                            if let entry = profile(id) {
                                Text(verbatim: entry.name).fontWeight(.medium)
                                Text(verbatim: entry.tool).font(.caption.monospaced()).foregroundStyle(Color.readableSecondary)
                            } else { Text("Missing profile").foregroundStyle(.orange) }
                            Spacer(minLength: 4)
                            Button { steps.swapAt(index, index - 1) } label: { Image(systemName: "chevron.up") }
                                .disabled(index == 0).accessibilityLabel("Move step \(index + 1) up")
                            Button { steps.swapAt(index, index + 1) } label: { Image(systemName: "chevron.down") }
                                .disabled(index + 1 == steps.count).accessibilityLabel("Move step \(index + 1) down")
                            Button(role: .destructive) { steps.remove(at: index) } label: { Image(systemName: "minus.circle") }
                                .accessibilityLabel("Remove step \(index + 1)")
                        }.buttonStyle(ActionStyle(.quiet, compact: true))
                    }
                }
                HStack {
                    Menu("Add profile step") {
                        ForEach(scopedProfiles) { profile in
                            Button { steps.append(profile.id) } label: { Text(verbatim: profile.name + " · " + profile.tool) }
                        }
                    }.disabled(scopedProfiles.isEmpty || steps.count >= CustomMCPRunbook.maxSteps)
                    Spacer()
                    Button("Save runbook (template only)") {
                        do {
                            _ = try registry.saveRunbook(name: name, scope: scope, profileIDs: steps)
                            name = ""; steps = []; problem = nil
                        } catch { problem = error.localizedDescription }
                    }.buttonStyle(ActionStyle(.secondary))
                        .disabled(registry.busy || registry.runbookActive || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || steps.count < 2)
                }
                if scopedProfiles.isEmpty {
                    Text("Create saved tool profiles in the server panel first.").font(.caption).foregroundStyle(Color.readableSecondary)
                }
                if let problem { Text(problem).font(.callout).foregroundStyle(.orange) }
            }.padding(.top, 8)
        }
        .confirmationDialog("Delete saved runbook?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { recipe in
            Button("Delete runbook", role: .destructive) {
                do { try registry.removeRunbook(recipe.id, scope: scope); problem = nil }
                catch { problem = error.localizedDescription }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { _ in
            Text("Only the saved sequence is removed. Existing tool profiles, call receipts and external effects are unchanged.")
        }
    }

    private func recipeCard(_ recipe: CustomMCPRunbook) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label(recipe.name, systemImage: "list.number").fontWeight(.medium)
                Spacer()
                Button(role: .destructive) { deleting = recipe } label: { Image(systemName: "trash") }
                    .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(registry.busy || registry.runbookActive)
                    .accessibilityLabel("Delete runbook \(recipe.name)")
            }
            ForEach(Array(recipe.profileIDs.enumerated()), id: \.offset) { index, id in
                if let item = profile(id) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(verbatim: "\(index + 1). " + item.name).fontWeight(.medium)
                            Spacer()
                            if registry.enabledProfiles.contains(id), registry.profileMatches(item, scope: scope) {
                                Label("Enabled for session", systemImage: "checkmark.circle").font(.caption).foregroundStyle(Color.readableSecondary)
                            } else {
                                Button("Enable exact profile") {
                                    do { try registry.enableProfile(id, scope: scope); problem = nil }
                                    catch { problem = error.localizedDescription }
                                }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!registry.invocationsAllowed || registry.busy || !registry.profileMatches(item, scope: scope) || registry.auditIssue)
                            }
                        }
                        Text(verbatim: item.tool + " · " + item.endpoint).font(.caption.monospaced()).foregroundStyle(Color.readableSecondary)
                        if !registry.profileMatches(item, scope: scope) {
                            Text("Discover the exact matching server tool in its server panel first.").font(.caption).foregroundStyle(.orange)
                        }
                    }
                } else {
                    Text("\(index + 1). Missing profile · this saved procedure is disabled").font(.callout).foregroundStyle(.orange)
                }
            }
            Button("Open runbook · review each call") {
                do {
                    let run = try registry.beginRunbook(recipe.id, scope: scope, origin: origin)
                    problem = nil; onStart(run.id)
                } catch { problem = error.localizedDescription }
            }.buttonStyle(ActionStyle(.secondary))
                .disabled(registry.busy || registry.runbookRun != nil || !registry.runbookAvailable(recipe, scope: scope))
        }.padding(11).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
    }
}

struct CustomMCPRunbookExecutionView: View {
    @ObservedObject var registry: CustomMCPRegistry
    @ObservedObject var model: ChatViewModel
    let runID: UUID
    let scope: CustomMCPScope
    let origin: CustomMCPResultOrigin?
    let authorize: @MainActor (CustomMCPScope) -> Bool
    let onClose: () -> Void
    @State private var arguments = "{}"
    @State private var problem: String?
    @State private var loadedStep: Int?

    private var run: CustomMCPRunbookRun? { registry.runbookRun.flatMap { $0.id == runID ? $0 : nil } }

    var body: some View {
        if let run {
            VStack(alignment: .leading, spacing: 11) {
                Label(run.runbook.name, systemImage: "list.number").font(.headline)
                Text("\(run.callIDs.count) of \(run.profiles.count) steps approved. A server response is not proof an action was safe or correct.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
                ForEach(Array(run.profiles.enumerated()), id: \.offset) { index, profile in
                    HStack {
                        let receipt = index < run.callIDs.count ? registry.auditRecords.first(where: { $0.id == run.callIDs[index] }) : nil
                        Image(systemName: receipt?.state == .completed ? "checkmark.circle" : receipt == nil ? "circle" : "exclamationmark.circle")
                            .foregroundStyle(receipt?.state == .completed ? Color.readableSecondary : receipt == nil ? Color.secondary : .orange)
                        Text(verbatim: "\(index + 1). " + profile.name)
                        Spacer()
                        Text(receipt?.state.label ?? "Not approved").font(.caption).foregroundStyle(Color.readableSecondary)
                    }
                }
                Divider()
                phaseContent(run)
                if let problem { Text(problem).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                if !run.phase.terminal {
                    Button("Stop runbook") { registry.stopRunbook(run.id) }.buttonStyle(ActionStyle(.quiet))
                        .accessibilityHint("Cancels any active request; does not undo an external action")
                }
            }
            .onAppear { prepareArguments(run) }
            .onChange(of: run.nextIndex) { _ in if let current = self.run { prepareArguments(current) } }
            .onChange(of: run.phase) { _ in if let current = self.run { prepareArguments(current) } }
        }
    }

    private func prepareArguments(_ run: CustomMCPRunbookRun) {
        guard run.phase == .ready, loadedStep != run.nextIndex else { return }
        loadedStep = run.nextIndex
        arguments = run.nextProfile?.savedArguments ?? "{}"
        problem = nil
    }

    /// The local model receives no earlier step output or saved arguments.
    /// A result can replace only this exact still-ready step's editor.
    @MainActor private func draftTarget() -> CustomMCPArgumentDraftTarget? {
        guard let run, run.phase == .ready, authorize(scope), let profile = run.nextProfile,
              registry.enabledProfiles.contains(profile.id), registry.profileMatches(profile, scope: scope),
              let definition = registry.definitions.first(where: { $0.id == profile.definitionID }),
              let discovery = registry.discoveries[definition.id],
              let tool = discovery.tools.first(where: { $0.name == profile.tool }),
              let route = model.endpoint, !model.selectedModel.isEmpty,
              !registry.storageIssue, !model.resetting, !model.changingProvider
        else { return nil }
        return .init(definition: definition, discoveryID: discovery.id, serverFingerprint: discovery.server.fingerprint,
                     tool: tool, scope: scope, origin: origin, route: route, model: model.selectedModel,
                     runbookLink: .init(runbookID: run.runbook.id, runID: run.id, step: run.nextIndex + 1, total: run.profiles.count))
    }

    @ViewBuilder private func phaseContent(_ run: CustomMCPRunbookRun) -> some View {
        switch run.phase {
        case .ready:
            if let profile = run.nextProfile {
                Text("Step \(run.nextIndex + 1) · Prepare exact arguments").font(.headline)
                Text(verbatim: profile.tool + " · " + profile.endpoint).font(.caption.monospaced()).textSelection(.enabled)
                if let tool = registry.discoveries[profile.definitionID]?.tools.first(where: { $0.name == profile.tool }) {
                    Text(verbatim: tool.description).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: "Unverified server claims: " + tool.hints.labels.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    DisclosureGroup("Advertised schema (untrusted)") {
                        Text(verbatim: tool.descriptor).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                Text("Edit JSON explicitly. Saved arguments are only a template. No previous tool result is inserted automatically.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
                TextEditor(text: $arguments).font(.system(.body, design: .monospaced))
                    .frame(minHeight: 100, maxHeight: 170).border(Color.secondary.opacity(0.3))
                if draftTarget() != nil {
                    CustomMCPArgumentDraftView(model: model, registry: registry,
                        currentTarget: { draftTarget() },
                        apply: { target, draft in
                            guard draftTarget() == target, !registry.busy else { return false }
                            arguments = draft; problem = nil; return true
                        }).id(run.id.uuidString + ":" + String(run.nextIndex))
                }
                Button("Review this exact step…") {
                    do {
                        guard authorize(scope) else { throw CustomMCPProblem.policy }
                        _ = try registry.reviewRunbookStep(run.id, arguments: arguments, scope: scope, origin: origin)
                        problem = nil
                    } catch { problem = error.localizedDescription }
                }.buttonStyle(ActionStyle(.secondary)).disabled(registry.busy)
            }
        case .reviewing(let id):
            if let preview = registry.preview, preview.id == id, let link = preview.runbookLink {
                Text("Review step \(link.step) of \(link.total)").font(.headline)
                Text(verbatim: preview.tool.name + " · " + preview.definition.endpoint).font(.callout.monospaced()).textSelection(.enabled)
                Text(verbatim: "Advertised server (not authenticated): " + preview.server.displayName + " · MCP " + preview.server.protocolVersion)
                    .font(.caption).foregroundStyle(Color.readableSecondary)
                Text(verbatim: "Unverified server claims: " + preview.tool.hints.labels.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                Text(verbatim: preview.arguments).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                if !preview.mirroredHeaders.isEmpty { CustomMCPHeaderReview(headers: preview.mirroredHeaders) }
                DisclosureGroup("Exact reviewed tool descriptor") {
                    Text(verbatim: preview.tool.descriptor).font(.caption.monospaced()).textSelection(.enabled)
                }
                Label("This exact call may write or send data. Approval applies only to this step, never the runbook or any later step. Chipmunk rechecks the scope, descriptor and local audit before dispatch.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Edit arguments") { registry.discard(id) }.buttonStyle(ActionStyle(.quiet))
                    Spacer()
                    Button("Approve and run this step once") {
                        let permission = authorize
                        if registry.confirm(id, authorized: { permission($0) }) { problem = nil }
                        else { problem = "Step expired, access changed, or audit storage failed. This runbook will not advance." }
                    }.buttonStyle(ActionStyle(.primary)).disabled(!registry.invocationsAllowed || registry.busy || registry.auditIssue)
                }
            } else {
                Text("This review is no longer current. Stop and inspect the server before starting again.").foregroundStyle(.orange)
            }
        case .running:
            HStack { ProgressView().controlSize(.small); Text("Running one approved step…") }
            Text("Stopping requests cancellation of the exact call; it cannot undo an action already dispatched.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
        case .reviewResult(let id):
            Text("Inspect step result before continuing").font(.headline)
            if case .completed(let text, false) = registry.outcome(id) {
                Text(verbatim: text).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else { Text("The response is no longer retained. Stop and inspect the server.").foregroundStyle(.orange) }
            Text("Untrusted server output. Continuing only opens the next editable step; nothing is sent, inferred or reused automatically.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            Button(run.nextProfile == nil ? "Acknowledge and finish runbook" : "Acknowledge result · next step") {
                do {
                    guard authorize(scope) else { registry.stopRunbook(run.id); throw CustomMCPProblem.policy }
                    try registry.continueRunbook(run.id, scope: scope, origin: origin)
                    problem = nil
                } catch { problem = error.localizedDescription }
            }.buttonStyle(ActionStyle(.primary)).disabled(registry.busy)
        case .completed:
            Label("Runbook finished", systemImage: "checkmark.circle").font(.headline)
            Text("Each step returned a response and was individually acknowledged. Verify external effects yourself. Local audit receipts remain; no output or permission is carried to a new run.")
                .font(.callout).foregroundStyle(Color.readableSecondary)
            Button("Close finished runbook", action: onClose).buttonStyle(ActionStyle(.secondary)).disabled(registry.busy)
        case .stopped:
            Label("Runbook stopped; no later step will run", systemImage: "stop.circle").font(.headline).foregroundStyle(.orange)
            Text("Completed or uncertain external actions are not rolled back, and a new run does not resume here. Check the server and receipts before deciding to repeat any step.")
                .font(.callout).foregroundStyle(Color.readableSecondary)
            if let last = run.callIDs.last, let outcome = registry.outcome(last) {
                switch outcome {
                case .completed(let text, _): Text(verbatim: text).font(.caption.monospaced()).textSelection(.enabled)
                case .notSent(let message): Text(message).font(.caption).foregroundStyle(Color.readableSecondary)
                case .uncertain: Text("The last action may already have occurred.").foregroundStyle(.orange)
                }
            }
            Button("Close stopped runbook", action: onClose).buttonStyle(ActionStyle(.secondary)).disabled(registry.busy)
        }
    }
}
