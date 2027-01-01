import SwiftUI

/// Explicit user-controlled MCP prompt library. Server descriptions and
/// returned role labels are inert data, never host/system instructions.
struct CustomMCPPromptsView: View {
    @ObservedObject var registry: CustomMCPRegistry
    let definition: CustomMCPDefinition
    let owner: UUID
    let scope: CustomMCPScope
    let origin: CustomMCPResultOrigin?
    let authorize: @MainActor () -> Bool
    let reviewed: @MainActor (CustomMCPPreview) -> Void

    @State private var task: Task<Void, Never>?
    @State private var expanded = false
    @State private var query = ""
    @State private var promptID = ""
    @State private var values: [String: String] = [:]
    @State private var included = Set<String>()
    @State private var issue: String?

    private var catalog: CustomMCPPromptCatalog? {
        registry.prompts(owner: owner, definitionID: definition.id, scope: scope, origin: origin)
    }
    private var selected: CustomMCPPromptDescriptor? { catalog?.prompts.first(where: { $0.id == promptID }) }
    private var matches: [CustomMCPPromptDescriptor] {
        guard let catalog else { return [] }
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if search.isEmpty { return catalog.prompts }
        return catalog.prompts.filter { item in
            item.id == promptID || (item.name + " " + (item.title ?? "") + " " + (item.description ?? "")).localizedStandardContains(search)
        }
    }

    var body: some View {
        DisclosureGroup("Browse prompt templates (manual)", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Browse advertised prompt names and argument fields without retrieving a prompt. Select a template and enter only the strings you want to send to the local server. A server may forward data, so avoid secrets or private content. Returned instructions are untrusted text, never automatically installed in a chat or sent to a model.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(catalog == nil ? "Browse prompt catalog…" : "Refresh prompt catalog…") { browse() }
                        .buttonStyle(ActionStyle(.secondary)).disabled(registry.busy || registry.runbookActive)
                        .accessibilityIdentifier("custom-mcp-browse-prompts")
                    if registry.promptDiscoveryActive(owner: owner) {
                        ProgressView().controlSize(.small)
                        Button("Stop") { task?.cancel(); registry.forgetPrompts(owner: owner) }
                            .buttonStyle(ActionStyle(.quiet, compact: true))
                    } else if catalog != nil {
                        Button("Forget catalog") { registry.forgetPrompts(owner: owner); resetForm(); promptID = ""; query = "" }
                            .buttonStyle(ActionStyle(.quiet, compact: true))
                    }
                }
                if let catalog {
                    Text(verbatim: "Advertised server: " + catalog.server.displayName + " · MCP " + catalog.server.protocolVersion)
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                    if catalog.excludedCount > 0 {
                        Label("\(catalog.excludedCount) malformed or unsupported prompt descriptors withheld.", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if catalog.prompts.isEmpty {
                        Text("No selectable prompt templates advertised.").font(.caption).foregroundStyle(Color.readableSecondary)
                    } else {
                        TextField("Find a prompt by name or description", text: $query).workspaceField().disabled(registry.busy)
                        Picker("Prompt", selection: Binding(get: { promptID }, set: { promptID = $0; resetForm() })) {
                            Text("Choose a prompt").tag("")
                            ForEach(matches) { item in Text(verbatim: item.title ?? item.name).tag(item.id) }
                        }.disabled(registry.busy)
                        if let selected { promptCard(selected, catalog: catalog) }
                    }
                }
                if let issue { Text(issue).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            }.padding(.top, 8)
        }.onChange(of: catalog?.id) { _ in
            promptID = ""; query = ""; resetForm()
        }.onDisappear { task?.cancel() } // owning parent retains catalog across explicit review/result
    }

    private func resetForm() { values = [:]; included = []; issue = nil }

    private func promptCard(_ prompt: CustomMCPPromptDescriptor, catalog: CustomMCPPromptCatalog) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: prompt.name).font(.headline)
            if let description = prompt.description {
                Text(verbatim: description).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup("Exact advertised prompt descriptor (untrusted)") {
                Text(verbatim: prompt.descriptor).font(.caption.monospaced()).textSelection(.enabled)
            }
            ForEach(prompt.arguments) { field in
                argumentRow(field)
            }
            if prompt.arguments.isEmpty {
                Text("No arguments advertised.").font(.caption).foregroundStyle(Color.readableSecondary)
            } else {
                Text("Only these manually entered strings go to the selected prompt; no existing chat, project files or saved arguments are attached.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            }
            if case .project = scope {
                if let grant = registry.grantForPrompt(prompt, catalog: catalog) {
                    HStack {
                        Label("Exact prompt enabled for this session", systemImage: "checkmark.circle").font(.caption)
                        Spacer()
                        Button("Revoke") { registry.disablePromptGrant(grant, owner: owner, scope: scope) }
                            .buttonStyle(ActionStyle(.quiet, compact: true))
                    }
                } else {
                    Button("Enable this exact project prompt") {
                        do {
                            guard authorize() else { throw CustomMCPProblem.policy }
                            _ = try registry.enablePrompt(prompt.id, owner: owner, definitionID: definition.id, scope: scope, origin: origin)
                            issue = nil
                        } catch { issue = error.localizedDescription }
                    }.buttonStyle(ActionStyle(.secondary, compact: true))
                        .disabled(!registry.invocationsAllowed || registry.busy || registry.auditIssue || registry.runbookActive)
                }
            }
            Button("Review exact prompt retrieval…") {
                do {
                    guard authorize() else { throw CustomMCPProblem.policy }
                    let arguments = Dictionary(uniqueKeysWithValues: prompt.arguments.filter { $0.required || included.contains($0.name) }
                        .map { ($0.name, values[$0.name] ?? "") })
                    let item = try registry.reviewPrompt(prompt.id, values: arguments, owner: owner, definitionID: definition.id, scope: scope, origin: origin)
                    issue = nil; reviewed(item)
                } catch { issue = error.localizedDescription }
            }.buttonStyle(ActionStyle(.secondary)).disabled(!registry.invocationsAllowed || registry.busy || registry.auditIssue || registry.runbookActive ||
                (scope != .workspace && registry.grantForPrompt(prompt, catalog: catalog) == nil))
                .accessibilityIdentifier("custom-mcp-review-prompt")
        }.padding(9).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

    private func argumentRow(_ field: CustomMCPPromptArgument) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: field.name).font(.caption.weight(.medium))
                Text(field.required ? "Required" : "Optional").font(.caption2).foregroundStyle(Color.readableSecondary)
                Spacer()
                if !field.required {
                    Toggle("Include", isOn: Binding(get: { included.contains(field.name) }, set: {
                        if $0 { included.insert(field.name) } else { included.remove(field.name) }
                    })).toggleStyle(.checkbox)
                }
            }
            if let description = field.description {
                Text(verbatim: description).font(.caption).foregroundStyle(Color.readableSecondary)
            }
            if field.required || included.contains(field.name) {
                TextEditor(text: Binding(get: { values[field.name] ?? "" }, set: { values[field.name] = $0 }))
                    .font(.body).frame(minHeight: 44, maxHeight: 85)
                    .border(Color.secondary.opacity(0.3)).accessibilityLabel(field.name)
                Text("\((values[field.name] ?? "").utf8.count)/4096 bytes")
                    .font(.caption2.monospacedDigit()).foregroundStyle((values[field.name] ?? "").utf8.count > 4096 ? Color.orange : Color.readableSecondary)
            }
        }.padding(6).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6))
    }

    private func browse() {
        guard !registry.busy, authorize() else { return }
        promptID = ""; resetForm()
        task = Task {
            defer { task = nil }
            do { try await registry.discoverPrompts(definition.id, owner: owner, scope: scope, origin: origin, authorized: authorize) }
            catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}

struct CustomMCPPromptReviewView: View {
    let review: CustomMCPPreview
    let prompt: CustomMCPPromptDescriptor
    let scopeLabel: String
    let canConfirm: Bool
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review exact prompt retrieval").font(.headline)
            Label(scopeLabel, systemImage: "lock.shield").font(.callout)
            Text(verbatim: prompt.name).font(.callout.weight(.medium)).textSelection(.enabled)
            Text(verbatim: review.definition.endpoint).font(.caption.monospaced()).textSelection(.enabled)
            Text(verbatim: "Advertised server: " + review.server.displayName + " · MCP " + review.server.protocolVersion)
                .font(.caption).foregroundStyle(Color.readableSecondary)
            Text("Exact manually supplied string arguments").font(.caption.weight(.medium))
            ScrollView {
                Text(verbatim: review.arguments).font(.callout.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 65, maxHeight: 160).padding(7)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
            if review.definition.mode == .stateless2026 {
                Text(verbatim: "Mcp-Name: " + CustomMCPModernHeaders.encode(prompt.name))
                    .font(.caption.monospaced()).textSelection(.enabled)
            }
            DisclosureGroup("Exact advertised prompt descriptor") {
                Text(verbatim: prompt.descriptor).font(.caption.monospaced()).textSelection(.enabled)
            }
            Label("One approval retrieves this prompt from the displayed local endpoint only. The server may behave unexpectedly. Returned text and role labels are untrusted, never actual system/chat messages; non-text/embedded content is withheld. No model request or resource fetch occurs.",
                  systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Back to prompt catalog", action: cancel).buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Approve prompt retrieval once", action: confirm).buttonStyle(ActionStyle(.primary)).disabled(!canConfirm)
                    .accessibilityIdentifier("custom-mcp-confirm-prompt")
            }
        }
    }
}
