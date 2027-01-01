import ChipmunkCore
import SwiftUI

/// All location, scope and model identity are local review bindings. The
/// inference packet itself contains only the owner's brief and tool input schema.
struct CustomMCPArgumentDraftTarget: Equatable, Sendable {
    let definition: CustomMCPDefinition
    let discoveryID: UUID
    let serverFingerprint: String
    let tool: CustomMCPTool
    let scope: CustomMCPScope
    let origin: CustomMCPResultOrigin?
    let route: LocalAPIEndpoint
    let model: String
    var runbookLink: CustomMCPRunbookLink? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.definition == rhs.definition && lhs.discoveryID == rhs.discoveryID &&
        lhs.serverFingerprint == rhs.serverFingerprint && lhs.tool.name.utf8.elementsEqual(rhs.tool.name.utf8) &&
        lhs.tool.descriptor.utf8.elementsEqual(rhs.tool.descriptor.utf8) && lhs.tool.description.utf8.elementsEqual(rhs.tool.description.utf8) &&
        lhs.scope == rhs.scope && lhs.origin == rhs.origin && lhs.route == rhs.route && lhs.model.utf8.elementsEqual(rhs.model.utf8) &&
        lhs.runbookLink == rhs.runbookLink
    }
}

/// Separate voluntary model interaction, not a tool approval. The result can
/// only replace the editable argument form after another deliberate click.
struct CustomMCPArgumentDraftView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var registry: CustomMCPRegistry
    let currentTarget: @MainActor () -> CustomMCPArgumentDraftTarget?
    let apply: @MainActor (CustomMCPArgumentDraftTarget, String) -> Bool

    @State private var brief = ""
    @State private var prepared: Review?
    @State private var candidate: CustomMCPArgumentDraft.Result?
    @State private var runningID: UUID?
    @State private var issue: String?
    @State private var notice: String?

    private struct Review: Equatable {
        let id = UUID()
        let target: CustomMCPArgumentDraftTarget
        let request: CustomMCPArgumentDraft
    }

    private var canPrepare: Bool {
        guard let target = currentTarget() else { return false }
        return !registry.busy && model.canPickModel && !model.models.isEmpty &&
            model.models.contains { $0.name.utf8.elementsEqual(target.model.utf8) }
    }

    var body: some View {
        DisclosureGroup("Draft arguments with a local model (optional)") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Only the request you type and the selected tool’s advertised input schema and description go to your selected local model. Chat history, prior arguments, results and project files are not included. A local server can forward data; never enter passwords, tokens, private records or sensitive file content here.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                if let target = currentTarget() {
                    Label("Model: " + target.model, systemImage: target.route.isOnDevice ? "apple.logo" : "desktopcomputer")
                        .font(.caption.weight(.medium)).textSelection(.enabled)
                    Text(verbatim: target.route.label).font(.caption).foregroundStyle(Color.readableSecondary).textSelection(.enabled)
                } else {
                    Text("Choose an available model and discovered tool first. Manual arguments remain available.")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                }
                HStack {
                    Text("Describe the arguments you need").font(.caption.weight(.medium))
                    Spacer()
                    Text("\(brief.utf8.count)/\(CustomMCPArgumentDraft.maxBriefBytes) bytes")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(brief.utf8.count > CustomMCPArgumentDraft.maxBriefBytes ? Color.orange : Color.readableSecondary)
                }
                TextEditor(text: $brief).font(.body).frame(minHeight: 64, maxHeight: 100)
                    .border(Color.secondary.opacity(0.3)).disabled(prepared != nil || runningID != nil)
                    .accessibilityLabel("Describe the arguments to draft")
                if let prepared {
                    requestCard(prepared)
                } else {
                    Button("Prepare model input…") { prepare() }
                        .buttonStyle(ActionStyle(.secondary)).disabled(!canPrepare || brief.utf8.count > CustomMCPArgumentDraft.maxBriefBytes || brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("custom-mcp-argument-draft-prepare")
                }
                if let issue { Text(issue).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                if let notice { Text(notice).font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true) }
            }.padding(.top, 8)
        }.onDisappear { discard() }
            .onChange(of: currentTarget()) { _ in
                if prepared != nil || runningID != nil {
                    discard(); issue = CustomMCPArgumentDraft.Issue.stale.localizedDescription
                }
            }
    }

    private func requestCard(_ review: Review) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Review exactly what will go to the model", systemImage: "eye")
                .font(.caption.weight(.medium))
            Text("The descriptor is untrusted. Generating a draft will not dispatch any plugin action or save anything.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            DisclosureGroup("System instructions") {
                Text(verbatim: CustomMCPArgumentDraft.instructions).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ScrollView {
                Text(verbatim: review.request.prompt).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 90, maxHeight: 176).padding(6).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6))
            if runningID == review.id {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Drafting arguments only…")
                    Spacer()
                    Button("Stop") { discard(); issue = "Stopped. No arguments were replaced." }
                        .buttonStyle(ActionStyle(.quiet))
                }
            } else if let candidate {
                candidateCard(review, candidate: candidate)
            } else {
                Button("Generate argument draft") { generate(review) }
                    .buttonStyle(ActionStyle(.primary)).disabled(!canPrepare || currentTarget() != review.target)
                    .accessibilityIdentifier("custom-mcp-argument-draft-generate")
            }
            if runningID == nil {
                Button("Discard draft and edit request") { discard() }.buttonStyle(ActionStyle(.quiet, compact: true))
            }
        }.padding(8).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func candidateCard(_ review: Review, candidate: CustomMCPArgumentDraft.Result) -> some View {
        switch candidate {
        case .needsInput(let detail):
            Label("Model asks for more information", systemImage: "questionmark.bubble").font(.caption.weight(.medium))
            Text(verbatim: detail).font(.callout).textSelection(.enabled)
            Text("Write a new request with the needed information or enter arguments manually. The tool has not been called.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
        case .arguments(let json):
            Label("Untrusted model draft — check every value", systemImage: "exclamationmark.bubble")
                .font(.caption.weight(.medium)).foregroundStyle(.orange)
            ScrollView {
                Text(verbatim: json).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 65, maxHeight: 180)
                .padding(6).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6))
            Text("This only replaces the argument editor. Inspect the resulting values, then separately review and approve the exact call. Never approve a model-invented value.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            Button("Replace argument editor with this draft") {
                guard currentTarget() == review.target, prepared?.id == review.id, runningID == nil,
                      apply(review.target, json) else {
                    discard(); issue = CustomMCPArgumentDraft.Issue.stale.localizedDescription; return
                }
                discard()
                notice = "Draft copied to editable JSON. The tool has not been called."
            }.buttonStyle(ActionStyle(.secondary)).disabled(registry.busy || currentTarget() != review.target)
                .accessibilityIdentifier("custom-mcp-argument-draft-apply")
        }
    }

    private func prepare() {
        issue = nil; notice = nil; candidate = nil
        guard canPrepare, let target = currentTarget() else { return }
        do { prepared = .init(target: target, request: try .init(tool: target.tool, mode: target.definition.mode, brief: brief)) }
        catch { issue = error.localizedDescription }
    }

    private func generate(_ review: Review) {
        guard prepared?.id == review.id, canPrepare, currentTarget() == review.target, runningID == nil else {
            issue = CustomMCPArgumentDraft.Issue.stale.localizedDescription; return
        }
        issue = nil; notice = nil; candidate = nil; runningID = review.id
        let admitted = model.runWorkspaceTask(for: .plugins) { client in
            defer { if runningID == review.id { runningID = nil } }
            do {
                guard prepared?.id == review.id, currentTarget() == review.target else { throw CustomMCPArgumentDraft.Issue.stale }
                let proposed = try await review.request.generate(client: client, model: review.target.model) {
                    if runningID == review.id { model.stopWorkspaceTask(for: .plugins) }
                }
                guard prepared?.id == review.id, currentTarget() == review.target, runningID == review.id else { return }
                candidate = proposed
            } catch {
                guard prepared?.id == review.id, runningID == review.id else { return }
                if let failure = error as? CustomMCPArgumentDraft.Issue { issue = failure.localizedDescription }
                else if let failure = error as? CustomMCPProblem { issue = failure.localizedDescription }
                else { issue = WorkspaceReply.problem(error) + " No arguments were replaced." }
            }
        }
        if !admitted { runningID = nil; issue = "Choose an available local model and wait for other generation to finish." }
    }

    private func discard() {
        if runningID != nil { runningID = nil; model.stopWorkspaceTask(for: .plugins) }
        prepared = nil; candidate = nil; issue = nil; notice = nil
    }
}
