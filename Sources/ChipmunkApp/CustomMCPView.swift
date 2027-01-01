import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Custom servers are a manual terminal-free launcher. Nothing advertised
/// by a server grants permission to execute, change the model, or insert chat text.
struct CustomMCPView: View {
    @ObservedObject var registry: CustomMCPRegistry
    @ObservedObject var model: ChatViewModel
    let fromTeam: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var showingStarter = false
    @State private var endpoint = "http://127.0.0.1:3000/mcp"
    @State private var protocolMode = CustomMCPProtocolMode.legacyHandshake
    @State private var selectedID: UUID?
    @State private var toolName = ""
    @State private var toolQuery = ""
    @State private var arguments = "{}"
    @State private var rawMode = true
    @State private var formValues: [String: String] = [:]
    @State private var includedFields = Set<String>()
    @State private var profileName = ""
    @State private var rememberArguments = false
    @State private var selectedProfileID: UUID?
    @State private var reviewID: UUID?
    @State private var confirmedID: UUID?
    @State private var problem: String?
    @State private var discoveryTask: Task<Void, Never>?
    @State private var removal: Removal?
    @State private var showingAudit = false
    @State private var importID: UUID?
    @State private var revisionReviewID: UUID?
    @State private var exportSelection = Set<UUID>()
    @State private var exportReview: ExportReview?
    @State private var notice: String?
    @State private var selectedBlocks = Set<Int>()
    @State private var draftReviewID: UUID?
    @State private var ownedRunbookID: UUID?
    @State private var resourceOwner = UUID()
    @State private var promptOwner = UUID()
    @State private var auditSelection = Set<UUID>()
    @State private var auditExportReview: AuditExportReview?

    private struct AuditExportReview {
        let scope: CustomMCPScope
        let selected: Set<UUID>
        let export: CustomMCPReceiptExport
        var destination: ReviewedPrivateExportDestination? = nil
    }

    private struct ExportReview {
        let definitionID: UUID
        let scope: CustomMCPScope
        let selected: Set<UUID>
        let manifest: CustomMCPManifest
        var destination: ReviewedPrivateExportDestination? = nil
    }

    private enum Removal {
        case server(UUID), profile(UUID, CustomMCPScope), audit(CustomMCPScope)
        var title: String {
            switch self {
            case .server: return "Remove local plugin?"
            case .profile: return "Remove saved tool profile?"
            case .audit: return "Clear custom plugin receipts?"
            }
        }
        var message: String {
            switch self {
            case .server: return "Forgets this server, its saved profiles and any inactive rollback revision in Chipmunk. Runbooks referencing removed profiles become disabled. It does not stop or uninstall the server. Existing audit metadata remains."
            case .profile: return "Disables this profile for the session and removes its saved template. Referencing runbooks become disabled. Cancellation cannot undo an action already sent."
            case .audit: return "Removes local call receipts for this exact scope only. Other projects, workspace receipts, server activity and external records are unchanged."
            }
        }
    }

    private var selected: CustomMCPDefinition? { registry.definitions.first { $0.id == selectedID } }
    private var tools: [CustomMCPTool] { selectedID.flatMap { registry.discoveries[$0]?.tools } ?? [] }
    private var filteredTools: [CustomMCPTool] {
        let query = toolQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return tools }
        return tools.filter { $0.name == toolName || ($0.name + " " + $0.description).localizedStandardContains(query) }
    }
    private var tool: CustomMCPTool? { tools.first { $0.name == toolName } }
    private var fields: [CustomMCPFormField]? {
        guard let tool else { return nil }
        return try? CustomMCPSchema.fields(tool)
    }
    private var currentReview: CustomMCPPreview? { registry.preview.flatMap { $0.id == reviewID ? $0 : nil } }
    private var scope: CustomMCPScope? { Self.scope(for: model) }
    private var currentOrigin: CustomMCPResultOrigin? { fromTeam ? nil : .chat(model.current?.id) }
    private var currentDraftReview: CustomMCPResultDraftPlan? {
        registry.resultDraftPreview.flatMap { $0.id == draftReviewID ? $0 : nil }
    }
    private var currentImport: CustomMCPImportPreview? { registry.importPreview.flatMap { $0.id == importID ? $0 : nil } }
    private var currentRevisionReview: CustomMCPRevisionPreview? { registry.revisionPreview.flatMap { $0.id == revisionReviewID ? $0 : nil } }

    @MainActor
    private static func scope(for model: ChatViewModel) -> CustomMCPScope? {
        guard !model.resetting else { return nil }
        return CustomMCPScope.current(projects: model.projects, chatID: model.current?.id)
    }

    private func scopeName(_ scope: CustomMCPScope) -> String {
        if case .project(let id) = scope, let project = model.projects.folders.first(where: { $0.id == id }) {
            return "Project · " + project.name
        }
        return scope.label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            SheetHeading(icon: "puzzlepiece.extension", title: "Custom local MCP",
                         detail: "Connect a running local HTTP server. Review and approve every tool call, resource read or prompt retrieval.")
            Text("Only this Mac’s loopback address is allowed. A trusted local server can still read or modify files, make network requests, or affect other accounts. Install and run it separately. Do not put passwords or access tokens in addresses or arguments.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if let scope {
                Label(scopeName(scope), systemImage: "lock.shield").font(.callout.weight(.medium))
                if case .project = scope {
                    Text("For this project, a saved profile must be enabled for this session before a one-time review. Enabling never permits automatic calls.")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                }
                let enabled = registry.profiles.filter { $0.scope == scope && registry.enabledProfiles.contains($0.id) }.count
                let resources = registry.resourceGrantCount(in: scope), prompts = registry.promptGrantCount(in: scope)
                HStack {
                    Text("\(enabled) tools · \(resources) resources · \(prompts) prompts enabled").font(.caption).foregroundStyle(Color.readableSecondary)
                    Spacer()
                    Button("Revoke all in scope") {
                        registry.revokeProfiles(in: scope); selectedProfileID = nil; discard()
                    }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(enabled == 0 && resources == 0 && prompts == 0)
                }
            } else {
                Label("Custom calls unavailable: this project is local-only or its metadata is invalid.", systemImage: "lock.fill")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if registry.storageIssue {
                Label("Saved plugin definitions or profiles could not be read or saved safely. Existing bytes are not overwritten.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if !registry.invocationsAllowed {
                Label("This library is not persistent. You can discover local catalogs and edit inert templates, but no tool call, resource read or prompt retrieval will be sent without durable receipt storage.", systemImage: "lock.shield")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if registry.auditIssue {
                VStack(alignment: .leading, spacing: 7) {
                    Label("Audit storage is unavailable. No additional custom calls will be sent until storage is restored.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Button("Reload receipt storage (no retry)") {
                        do {
                            try registry.reloadAudit()
                            selectedProfileID = nil; selectedBlocks = []; auditSelection = []; exportSelection = []
                            confirmedID = nil; discard(); discardResultDraft(); auditExportReview = nil
                            problem = nil; notice = "Receipt storage reloaded. Discover and grant access again; no call was retried."
                        } catch { problem = error.localizedDescription }
                    }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(registry.busy || registry.runbookActive)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let run = registry.runbookRun {
                        runbookPanel(run)
                    } else if let plan = currentDraftReview {
                        resultDraftCard(plan)
                    } else if let audit = auditExportReview {
                        auditExportCard(audit)
                    } else if let id = confirmedID {
                        result(id)
                    } else if let revision = currentRevisionReview {
                        CustomMCPRevisionReviewView(preview: revision,
                            canConfirm: scope == .workspace && !registry.busy && !registry.runbookActive,
                            cancel: { discardRevisionReview() },
                            confirm: { confirmRevisionReview(revision) })
                    } else if let candidate = currentImport {
                        manifestImportCard(candidate)
                    } else if let export = exportReview {
                        manifestExportCard(export)
                    } else if let review = currentReview {
                        reviewCard(review)
                    } else if !registry.storageIssue {
                        definitionForm
                        if let scope {
                            CustomMCPRunbookManager(registry: registry, scope: scope, origin: currentOrigin) { id in
                                ownedRunbookID = id; auditExportReview = nil; problem = nil; notice = nil
                            }.id(scope)
                        }
                        if let selected { serverCard(selected) }
                    }
                    if registry.runbookRun == nil && auditExportReview == nil { auditCard }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 280, maxHeight: 520)
            if let problem {
                Text(problem).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let notice {
                Text(notice).font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Spacer()
                Button("Close") { closeOwnedRunbook(); discoveryTask?.cancel(); registry.forgetResources(owner: resourceOwner); registry.forgetPrompts(owner: promptOwner); discard(); discardManifest(); discardRevisionReview(); discardResultDraft(); auditExportReview = nil; dismiss() }
                    .buttonStyle(ActionStyle(.primary))
            }
        }.padding(24).frame(width: 660)
            .onDisappear { closeOwnedRunbook(); discoveryTask?.cancel(); registry.forgetResources(owner: resourceOwner); registry.forgetPrompts(owner: promptOwner); discard(); discardManifest(); discardRevisionReview(); discardResultDraft(); auditExportReview = nil }
            .onChange(of: scope) { _ in
                closeOwnedRunbook(); discoveryTask?.cancel(); registry.forgetResources(owner: resourceOwner); registry.forgetPrompts(owner: promptOwner); discard(); discardManifest(); discardRevisionReview(); discardResultDraft(); auditExportReview = nil
                selectedBlocks = []; exportSelection = []; auditSelection = []
                if let id = confirmedID, registry.activeID == id { registry.cancel(id) }
                selectedProfileID = nil; profileName = ""; rememberArguments = false
                problem = "Project access changed. Choose and review the tool again."
            }
            .onChange(of: model.current?.id) { _ in
                if !fromTeam {
                    closeOwnedRunbook(); registry.forgetResources(owner: resourceOwner); registry.forgetPrompts(owner: promptOwner); discard(); discardRevisionReview(); discardResultDraft(); selectedBlocks = []; auditExportReview = nil
                    if let id = confirmedID, registry.activeID == id { registry.cancel(id) }
                }
            }
            .confirmationDialog(removal?.title ?? "Confirm removal", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
                                titleVisibility: .visible, presenting: removal) { item in
                Button("Remove", role: .destructive) { performRemoval(item); removal = nil }
                Button("Cancel", role: .cancel) { removal = nil }
            } message: { item in Text(item.message) }
            .sheet(isPresented: $showingStarter) { CustomMCPStarterKitView() }
    }

    private func performRemoval(_ item: Removal) {
        do {
            switch item {
            case .server(let id):
                guard scope == .workspace else { throw CustomMCPProblem.stale }
                try registry.remove(id)
                if selectedID == id { select(nil) }
            case .profile(let id, let expected):
                guard scope == expected else { throw CustomMCPProblem.stale }
                try registry.removeProfile(id, scope: expected)
                if selectedProfileID == id { selectedProfileID = nil; discard() }
            case .audit(let expected):
                guard scope == expected else { throw CustomMCPProblem.stale }
                try registry.clearAudit(scope: expected)
                auditSelection = []; auditExportReview = nil
            }
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    @ViewBuilder private func runbookPanel(_ run: CustomMCPRunbookRun) -> some View {
        if ownedRunbookID == run.id, let scope, scope == run.runbook.scope, currentOrigin == run.origin {
            CustomMCPRunbookExecutionView(registry: registry, model: model, runID: run.id, scope: scope, origin: run.origin,
                authorize: { [weak source = model] expected in
                    guard let source, Self.scope(for: source) == expected else { return false }
                    return run.origin.map { $0 == .chat(source.current?.id) } ?? true
                }, onClose: {
                    registry.dismissRunbook(run.id); ownedRunbookID = nil; chooseTool(toolName)
                })
        } else {
            VStack(alignment: .leading, spacing: 9) {
                Label(run.phase.terminal ? "A previous runbook is stopped or finished" : "A runbook is open elsewhere", systemImage: "list.number").font(.headline)
                Text(run.phase.terminal ? "Dismiss its local execution state to create a new review. Existing call receipts and external actions are unchanged." : "One runbook can be open at a time. Return to the window where it was started. Closing or revoking its scope stops it; no step resumes automatically.")
                    .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                if run.phase.terminal {
                    Button("Dismiss previous runbook") { registry.dismissRunbook(run.id); ownedRunbookID = nil }
                        .buttonStyle(ActionStyle(.secondary)).disabled(registry.busy)
                }
            }
        }
    }

    private func closeOwnedRunbook() {
        guard let id = ownedRunbookID else { return }
        registry.stopRunbook(id)
        registry.dismissRunbook(id)
        ownedRunbookID = nil
    }

    private var definitionForm: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Saved local servers").font(.headline)
                Spacer()
                Button("Developer starter…") { showingStarter = true }
                    .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(registry.busy)
                    .accessibilityIdentifier("custom-mcp-developer-starter")
                Button("Import .chipplugin…") { importManifest() }
                    .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(registry.busy || scope == nil)
            }
            if registry.definitions.isEmpty { Text("No custom plugins added.").font(.callout).foregroundStyle(Color.readableSecondary) }
            ForEach(registry.definitions) { definition in
                HStack(alignment: .top) {
                    Button { select(definition.id) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: selectedID == definition.id ? "checkmark.circle.fill" : "circle")
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: definition.name).fontWeight(.medium)
                                Text(verbatim: definition.endpoint).font(.caption.monospaced()).foregroundStyle(Color.readableSecondary)
                                Text(definition.mode.label).font(.caption2).foregroundStyle(Color.readableSecondary)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain).disabled(registry.busy)
                    Button(role: .destructive) { removal = .server(definition.id) } label: { Image(systemName: "trash") }
                        .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(registry.busy || scope != .workspace)
                        .help("Global server definitions can only be removed from workspace scope")
                        .accessibilityLabel("Remove \(definition.name)")
                }.padding(9).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            }
            Text("Add a local server").font(.headline)
            TextField("Plugin name", text: $name).workspaceField()
            TextField("http://127.0.0.1:3000/mcp", text: $endpoint).workspaceField()
            Picker("Protocol", selection: $protocolMode) {
                ForEach(CustomMCPProtocolMode.allCases, id: \.self) { mode in Text(mode.label).tag(mode) }
            }.pickerStyle(.menu)
            Text("Choose the protocol your server supports. Chipmunk does not probe alternatives or fall back. Stateless mode supports reviewed tools, resource text reads and prompt retrieval; no extra input requests, extensions, remote auth or subscriptions.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            Button("Add custom plugin") {
                do {
                    try registry.add(name: name, endpoint: endpoint, mode: protocolMode)
                    select(registry.definitions.last?.id)
                    name = ""
                } catch { problem = error.localizedDescription }
            }.buttonStyle(ActionStyle(.secondary)).disabled(registry.busy || scope == nil || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func select(_ id: UUID?) {
        registry.forgetResources(owner: resourceOwner)
        registry.forgetPrompts(owner: promptOwner)
        selectedID = id
        exportSelection = []; toolQuery = ""
        chooseTool("")
    }

    private func chooseTool(_ name: String) {
        discard()
        toolName = name; arguments = "{}"; selectedProfileID = nil
        formValues = [:]; includedFields = []; profileName = ""; rememberArguments = false
        if let fields {
            for field in fields { formValues[field.name] = field.initial }
            rawMode = false
        } else { rawMode = true }
        problem = nil; notice = nil
    }

    private func startDiscovery(_ definition: CustomMCPDefinition) {
        guard let approvedScope = scope else { return }
        chooseTool(""); toolQuery = ""
        discoveryTask = Task {
            defer { discoveryTask = nil }
            do {
                try await registry.discover(definition.id) { [weak source = model] in
                    source.map { Self.scope(for: $0) == approvedScope } ?? false
                }
                if !Task.isCancelled { chooseTool(tools.first?.name ?? "") }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }

    private func serverCard(_ definition: CustomMCPDefinition) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider()
            Text(verbatim: definition.name).font(.headline)
            Text(verbatim: definition.endpoint).font(.callout.monospaced()).textSelection(.enabled)
            Text(definition.mode.label).font(.caption.weight(.medium)).foregroundStyle(Color.readableSecondary)
            if let digest = definition.manifestDigest {
                Text("Local manifest revision " + String(digest.prefix(12)) + " · not authenticated")
                    .font(.caption.monospaced()).foregroundStyle(Color.readableSecondary)
            }
            if scope == .workspace { revisionControls(definition) }
            HStack {
                Button(registry.discoveries[definition.id] == nil ? "Discover tools…" : "Refresh tool list…") { startDiscovery(definition) }
                    .buttonStyle(ActionStyle(.primary)).disabled(registry.busy || discoveryTask != nil || scope == nil)
                Button("Forget discovered tools") {
                    do { try registry.forgetDiscovery(definition.id); chooseTool("") }
                    catch { problem = error.localizedDescription }
                }.buttonStyle(ActionStyle(.quiet)).disabled(registry.busy || registry.discoveries[definition.id] == nil)
            }
            if registry.discovering == definition.id {
                HStack { ProgressView().controlSize(.small); Text("Reading the local server’s advertised tools…") }
            } else if let discovery = registry.discoveries[definition.id] {
                advertisedServer(discovery.server)
                if !discovery.excludedTools.isEmpty {
                    Label("\(discovery.excludedTools.count) advertised tools withheld: unsafe display metadata or invalid/unsupported parameter-header schemas.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: discovery.excludedTools.joined(separator: ", ")).font(.caption.monospaced()).foregroundStyle(Color.readableSecondary)
                }
                if tools.isEmpty { Text("The server did not advertise any tools.").foregroundStyle(Color.readableSecondary) }
            }
            profilesCard(definition, scope: scope)
            if let scope {
                let origin = currentOrigin
                CustomMCPResourcesView(registry: registry, definition: definition, owner: resourceOwner,
                    scope: scope, origin: origin, authorize: { [weak source = model] in
                        guard let source, Self.scope(for: source) == scope else { return false }
                        return origin.map { $0 == .chat(source.current?.id) } ?? true
                    }, reviewed: { item in
                        reviewID = item.id; problem = nil; notice = nil
                    }).id(definition.id.uuidString + scope.label)
                CustomMCPPromptsView(registry: registry, definition: definition, owner: promptOwner,
                    scope: scope, origin: origin, authorize: { [weak source = model] in
                        guard let source, Self.scope(for: source) == scope else { return false }
                        return origin.map { $0 == .chat(source.current?.id) } ?? true
                    }, reviewed: { item in
                        reviewID = item.id; problem = nil; notice = nil
                    }).id(definition.id.uuidString + scope.label + ":prompts")
                exportControls(definition, scope: scope)
            }
            if !tools.isEmpty {
                Text("Untrusted server descriptions").font(.caption).foregroundStyle(Color.readableSecondary)
                TextField("Find tools by name or description", text: $toolQuery).workspaceField()
                    .disabled(registry.busy || scope == nil)
                Picker("Tool", selection: Binding(get: { toolName }, set: { chooseTool($0) })) {
                    Text("Choose a tool").tag("")
                    ForEach(filteredTools) { tool in Text(verbatim: tool.name).tag(tool.name) }
                }.disabled(registry.busy || scope == nil)
                if let tool {
                    Text(verbatim: tool.description).font(.callout).fixedSize(horizontal: false, vertical: true)
                    advertisedHints(tool)
                    DisclosureGroup("Advertised tool schema and metadata") {
                        Text(verbatim: tool.descriptor).font(.caption.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    argumentCard(tool)
                    if scope != nil {
                        CustomMCPArgumentDraftView(model: model, registry: registry,
                            currentTarget: { argumentDraftTarget() },
                            apply: { target, draft in
                                guard argumentDraftTarget() == target, !registry.busy,
                                      reviewID == nil, confirmedID == nil else { return false }
                                arguments = draft; rawMode = true; problem = nil; notice = nil
                                return true
                            }).id(definition.id.uuidString + ":" + tool.name)
                    }
                    if let scope {
                        saveProfileCard(definition, tool: tool, scope: scope)
                        if case .project = scope, selectedProfileID == nil {
                            Text("Save or select a matching profile, then enable it for this session before reviewing a project call.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        Button("Review exact tool call…") {
                            do {
                                let review = try registry.review(definition: definition.id, tool: tool.name, arguments: input(tool),
                                                                 scope: scope, profileID: selectedProfileID, origin: currentOrigin)
                                reviewID = review.id; problem = nil
                            } catch { problem = error.localizedDescription }
                        }.buttonStyle(ActionStyle(.secondary))
                            .disabled(!registry.invocationsAllowed || registry.busy || registry.auditIssue || !tool.hints.directCallSupported || (scope != .workspace && selectedProfileID == nil))
                    }
                }
            }
        }
    }

    private func advertisedServer(_ snapshot: CustomMCPServerSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Advertised server (not authenticated)", systemImage: "server.rack").font(.caption.weight(.medium))
            Text(verbatim: snapshot.displayName + " · MCP " + snapshot.protocolVersion).font(.callout).textSelection(.enabled)
            Text(verbatim: "Capabilities advertised: " + snapshot.capabilities.joined(separator: ", ") + " · manual tools, resource reads and prompt retrieval")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            Text("Metadata fingerprint " + String(snapshot.fingerprint.prefix(12))).font(.caption.monospaced()).foregroundStyle(Color.readableSecondary)
        }.padding(8).frame(maxWidth: .infinity, alignment: .leading).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
    }

    private func advertisedHints(_ tool: CustomMCPTool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Unverified server claims · never permissions").font(.caption.weight(.medium)).foregroundStyle(.orange)
            Text(verbatim: tool.hints.labels.joined(separator: " · ")).font(.caption).foregroundStyle(Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func profilesCard(_ definition: CustomMCPDefinition, scope: CustomMCPScope?) -> some View {
        let available = registry.profiles.filter { $0.definitionID == definition.id && $0.scope == scope }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Saved tool profiles · \(available.count)").font(.headline)
            Text("Profiles are templates, not permissions. Restored profiles start disabled; refresh and explicitly enable them again. Every call still needs approval.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            ForEach(available) { profile in
                let enabled = registry.enabledProfiles.contains(profile.id)
                let matches = registry.profileMatches(profile, scope: profile.scope)
                let inScope = scope == profile.scope
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Image(systemName: selectedProfileID == profile.id ? "checkmark.circle.fill" : "bookmark")
                        Text(verbatim: profile.name).fontWeight(.medium)
                        Spacer()
                        Text(verbatim: profile.tool).font(.caption.monospaced()).foregroundStyle(Color.readableSecondary)
                    }
                    Text(scopeName(profile.scope)).font(.caption).foregroundStyle(Color.readableSecondary)
                    Text(!matches ? "Discover the exact matching server/tool again (changed schema or advertised server metadata requires a new profile)." :
                         (enabled ? "Enabled for this session; approval still required" : "Disabled"))
                        .font(.caption).foregroundStyle(matches ? Color.readableSecondary : .orange)
                    if profile.serverFingerprint == nil {
                        Text("Portable or older template: each new review binds the currently advertised server metadata.").font(.caption2).foregroundStyle(Color.readableSecondary)
                    }
                    HStack {
                        if enabled {
                            Button("Use template") {
                                chooseTool(profile.tool); selectedProfileID = profile.id
                                if let saved = profile.savedArguments { arguments = saved; rawMode = true }
                            }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(registry.busy || !matches || !inScope)
                            Button("Revoke") {
                                registry.disableProfile(profile.id)
                                if selectedProfileID == profile.id { selectedProfileID = nil; discard() }
                            }.buttonStyle(ActionStyle(.quiet, compact: true))
                        } else {
                            Button("Enable for this session") {
                                do {
                                    guard inScope else { return }
                                    try registry.enableProfile(profile.id, scope: profile.scope)
                                    chooseTool(profile.tool); selectedProfileID = profile.id
                                    if let saved = profile.savedArguments { arguments = saved; rawMode = true }
                                } catch { problem = error.localizedDescription }
                            }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!registry.invocationsAllowed || registry.busy || !matches || !inScope || registry.auditIssue)
                        }
                        Spacer()
                        Button(role: .destructive) { removal = .profile(profile.id, profile.scope) } label: { Image(systemName: "trash") }
                            .buttonStyle(ActionStyle(.quiet, compact: true)).accessibilityLabel("Remove profile \(profile.name)")
                    }
                }.padding(9).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func revisionControls(_ definition: CustomMCPDefinition) -> some View {
        DisclosureGroup("Local plugin revisions") {
            VStack(alignment: .leading, spacing: 7) {
                Text("Activate a same-name data-only manifest or restore the previous local configuration. Every affected profile is disabled; no server program or external data is changed.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                Button("Update from .chipplugin…") { prepareRevisionUpdate(definition) }
                    .buttonStyle(ActionStyle(.secondary, compact: true))
                    .accessibilityIdentifier("custom-mcp-update-revision")
                    .disabled(registry.busy || registry.runbookActive)
                if let previous = registry.previousRevisionSummary(definition.id, scope: .workspace) {
                    Text("Previous local revision · " + previous.definition.mode.label + " · " + String(previous.total) + " retained templates")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                    HStack {
                        Button("Review rollback…") {
                            do { beginRevisionReview(try registry.prepareRevisionRollback(definition.id, scope: .workspace)) }
                            catch { problem = error.localizedDescription }
                        }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(registry.busy || registry.runbookActive)
                        Button("Forget rollback slot…") {
                            do { beginRevisionReview(try registry.prepareRevisionForget(definition.id, scope: .workspace)) }
                            catch { problem = error.localizedDescription }
                        }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(registry.busy || registry.runbookActive)
                    }
                } else {
                    Text("No previous revision retained. An update creates one rollback slot.")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                }
            }.padding(.top, 8)
        }
    }

    private func prepareRevisionUpdate(_ definition: CustomMCPDefinition) {
        guard scope == .workspace else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose a data-only revision for " + definition.name
        panel.allowedContentTypes = [CustomMCPManifest.contentType]
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false; panel.resolvesAliases = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard scope == .workspace, selectedID == definition.id, registry.definitions.contains(definition) else { throw CustomMCPProblem.stale }
            let manifest = try CustomMCPManifest.read(url)
            beginRevisionReview(try registry.prepareRevisionUpdate(manifest, replacing: definition.id, scope: .workspace))
        } catch { problem = error.localizedDescription }
    }

    private func beginRevisionReview(_ item: CustomMCPRevisionPreview) {
        discard(); discardManifest(); discardResultDraft(); auditExportReview = nil
        revisionReviewID = item.id; problem = nil; notice = nil
    }

    private func discardRevisionReview() {
        if let revisionReviewID { registry.discardRevision(revisionReviewID) }
        revisionReviewID = nil
    }

    private func confirmRevisionReview(_ item: CustomMCPRevisionPreview) {
        do {
            let id = try registry.confirmRevision(item.id, authorized: { [weak source = model] expected in
                source.map { Self.scope(for: $0) == expected } ?? false
            })
            revisionReviewID = nil
            if item.kind == .forget {
                notice = "Previous local revision forgotten. Current discovery and grants remain unchanged."
            } else {
                select(id)
                notice = "Local revision active. Discover tools and explicitly enable matching profiles again."
            }
            problem = nil
        } catch { problem = error.localizedDescription; discardRevisionReview() }
    }

    private func importManifest() {
        guard let scope else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose a data-only plugin manifest"
        panel.allowedContentTypes = [CustomMCPManifest.contentType]
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false; panel.resolvesAliases = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard self.scope == scope else { throw CustomMCPProblem.policy }
            let manifest = try CustomMCPManifest.read(url)
            let candidate = try registry.prepareImport(manifest, scope: scope)
            discard(); importID = candidate.id; exportReview = nil; notice = nil; problem = nil
        } catch { problem = error.localizedDescription }
    }

    private func exportControls(_ definition: CustomMCPDefinition, scope: CustomMCPScope) -> some View {
        let candidates = registry.profiles.filter { $0.definitionID == definition.id && $0.scope == scope }
        return DisclosureGroup("Export a data-only plugin manifest") {
            VStack(alignment: .leading, spacing: 7) {
                Text("The endpoint/name are included. Select up to 24 profile templates to share their names, tool names and schema fingerprints only. Arguments and permissions are intentionally excluded.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
                ForEach(candidates) { profile in
                    Toggle(profile.name + " · " + profile.tool, isOn: Binding(get: { exportSelection.contains(profile.id) }, set: {
                        if $0 { exportSelection.insert(profile.id) } else { exportSelection.remove(profile.id) }
                    })).toggleStyle(.checkbox)
                        .disabled(!exportSelection.contains(profile.id) && exportSelection.count >= CustomMCPManifest.maxTemplates)
                }
                Button("Review export…") {
                    do {
                        let include = exportSelection.intersection(Set(candidates.map(\.id)))
                        let manifest = try registry.exportManifest(definition: definition.id, scope: scope, include: include)
                        discard()
                        exportReview = ExportReview(definitionID: definition.id, scope: scope, selected: include, manifest: manifest)
                        problem = nil; notice = nil
                    } catch { problem = error.localizedDescription }
                }.buttonStyle(ActionStyle(.secondary)).disabled(registry.busy)
            }.padding(.top, 7)
        }
    }

    private func manifestDetails(_ manifest: CustomMCPManifest, scope: CustomMCPScope) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Name", value: manifest.name)
            LabeledContent("Scope", value: scopeName(scope))
            LabeledContent("Protocol", value: manifest.mode.label)
            Text(verbatim: manifest.endpoint).font(.callout.monospaced()).textSelection(.enabled)
            if manifest.profiles.isEmpty {
                Text("No profile templates included.").font(.caption).foregroundStyle(Color.readableSecondary)
            }
            ForEach(Array(manifest.profiles.enumerated()), id: \.offset) { entry in
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: entry.element.name).fontWeight(.medium)
                    Text(verbatim: entry.element.tool).font(.caption.monospaced())
                    Text(verbatim: entry.element.descriptorDigest).font(.caption2.monospaced()).textSelection(.enabled)
                        .foregroundStyle(Color.readableSecondary)
                }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
            }
            DisclosureGroup("Exact canonical manifest JSON") {
                if let bytes = try? manifest.encoded() {
                    Text(verbatim: String(decoding: bytes, as: UTF8.self)).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        }
    }

    private func manifestImportCard(_ candidate: CustomMCPImportPreview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review plugin installation").font(.headline)
            Text("This imports untrusted data only. Chipmunk does not install a program, authenticate, discover tools or run anything. The new definition and profile templates are inert until you manually discover and review them.")
                .font(.callout).foregroundStyle(Color.readableSecondary)
            manifestDetails(candidate.manifest, scope: candidate.scope)
            Label("Confirm the local destination carefully. A matching schema fingerprint is not proof of server identity or behavior.", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
            HStack {
                Button("Cancel") { discardManifest() }.buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Install definition and disabled templates") {
                    do {
                        let id = try registry.confirmImport(candidate.id, authorized: { [weak source = model] expected in
                            source.map { Self.scope(for: $0) == expected } ?? false
                        })
                        importID = nil; select(id); notice = "Installed locally. Discover and review tools separately."
                    } catch { problem = error.localizedDescription; discardManifest() }
                }.buttonStyle(ActionStyle(.primary)).disabled(registry.busy || scope != candidate.scope)
            }
        }
    }

    private func manifestExportCard(_ item: ExportReview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review portable plugin export").font(.headline)
            Text("Only the fields below will be saved. No arguments, project IDs, credentials, grants, call receipts or executable files are included. Do not share a secret endpoint path. Choose a new filename; existing files are never overwritten.")
                .font(.callout).foregroundStyle(Color.readableSecondary)
            manifestDetails(item.manifest, scope: item.scope)
            if let bytes = try? item.manifest.encoded() {
                Text("SHA-256: " + ReviewedPrivateExportDestination.digest(bytes)).font(.caption.monospaced()).textSelection(.enabled)
                DisclosureGroup("Exact manifest JSON bytes") {
                    Text(verbatim: String(decoding: bytes, as: UTF8.self)).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
            if let destination = item.destination {
                Label("New private file · no overwrite", systemImage: "doc.badge.plus").font(.caption.weight(.medium))
                Text(verbatim: destination.url.path).font(.caption.monospaced()).textSelection(.enabled)
            }
            HStack {
                Button("Cancel") { discardManifest() }.buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button(item.destination == nil ? "Choose new file…" : "Choose another…") {
                    do {
                        let bytes = try item.manifest.encoded()
                        guard scope == item.scope,
                              try registry.exportManifest(definition: item.definitionID, scope: item.scope, include: item.selected).encoded() == bytes else { throw CustomMCPProblem.stale }
                        let panel = NSSavePanel(); panel.title = "Choose a new plugin manifest file"
                        panel.allowedContentTypes = [CustomMCPManifest.contentType]; panel.nameFieldStringValue = item.manifest.exportName
                        guard panel.runModal() == .OK, let url = panel.url else { return }
                        guard scope == item.scope, try registry.exportManifest(definition: item.definitionID, scope: item.scope, include: item.selected).encoded() == bytes else { throw CustomMCPProblem.stale }
                        try model.libraries?.checkDestination(url)
                        let destination = try ReviewedPrivateExportDestination.prepare(url, bytes: bytes, fileExtension: "chipplugin", limit: CustomMCPManifest.maximum)
                        try model.libraries?.checkDestination(destination.url)
                        var updated = item; updated.destination = destination; exportReview = updated; problem = nil
                    } catch { exportReview?.destination = nil; problem = error.localizedDescription }
                }.buttonStyle(ActionStyle(.secondary)).disabled(registry.busy || scope != item.scope)
                if let destination = item.destination {
                    Button("Export reviewed file") {
                        do {
                            guard scope == item.scope else { throw CustomMCPProblem.stale }
                            try model.libraries?.checkDestination(destination.url)
                            try registry.publishManifestExport(item.manifest, definition: item.definitionID, scope: item.scope, selected: item.selected, destination: destination)
                            exportReview = nil; problem = nil; notice = "Saved " + destination.filename
                        } catch { problem = error.localizedDescription }
                    }.buttonStyle(ActionStyle(.primary)).disabled(registry.busy || scope != item.scope)
                }
            }
        }
    }

    private func discardManifest() {
        if let importID { registry.discardImport(importID) }
        importID = nil; exportReview = nil
    }

    /// Drafting receives only this exact currently selected route/tool and
    /// scope. It never obtains a profile grant or a registry call preview.
    @MainActor private func argumentDraftTarget() -> CustomMCPArgumentDraftTarget? {
        guard let selected, let tool, let scope, let discovery = registry.discoveries[selected.id],
              discovery.tools.contains(tool), let route = model.endpoint, !model.selectedModel.isEmpty,
              !registry.storageIssue, !model.resetting, !model.changingProvider
        else { return nil }
        return .init(definition: selected, discoveryID: discovery.id, serverFingerprint: discovery.server.fingerprint,
                     tool: tool, scope: scope, origin: currentOrigin, route: route, model: model.selectedModel)
    }

    private func input(_ tool: CustomMCPTool) throws -> String {
        if rawMode || fields == nil { return try CustomMCPSchema.checked(arguments, for: tool) }
        guard let fields else { throw CustomMCPProblem.invalidArguments }
        return try CustomMCPSchema.arguments(fields, values: formValues, include: includedFields, tool: tool)
    }

    private func argumentCard(_ tool: CustomMCPTool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Arguments").font(.headline)
                Spacer()
                if fields != nil {
                    Button(rawMode ? "Use typed fields" : "Edit JSON") {
                        if rawMode {
                            guard let fields else { return }
                            // Explicit switching reconstructs only advertised
                            // fields; raw JSON remains the option for extras.
                            guard let object = try? JSONSerialization.jsonObject(with: Data(arguments.utf8)) as? [String: Any] else {
                                problem = "Enter a valid JSON object before switching."; return
                            }
                            guard Set(object.keys).isSubset(of: Set(fields.map(\.name))) else {
                                problem = "Keep raw JSON to preserve extra fields."; return
                            }
                            var values: [String: String] = [:]; var included = Set<String>()
                            for field in fields {
                                values[field.name] = field.initial
                                if let value = object[field.name] {
                                    guard CustomMCPSchema.typeMatches(field.kind.rawValue, value: value) else {
                                        problem = "Keep raw JSON to edit complex fields."; return
                                    }
                                    if field.kind == .string, field.options.isEmpty, let value = value as? String { values[field.name] = value }
                                    else if let text = try? CustomMCPSchema.fragment(value) { values[field.name] = text }
                                    included.insert(field.name)
                                }
                            }
                            formValues = values; includedFields = included; rawMode = false; problem = nil
                        } else {
                            do { arguments = try input(tool); rawMode = true; problem = nil }
                            catch {
                                // Preserve whatever was previously typed while
                                // offering raw JSON for advanced correction.
                                problem = error.localizedDescription; rawMode = true
                            }
                        }
                    }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(registry.busy)
                }
            }
            if !rawMode, let fields {
                ForEach(fields) { field in fieldRow(field) }
                Text("Typed fields cover simple advertised constraints. The server still validates all inputs.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            } else {
                Text("Raw JSON · advanced constraints or unsafe typed display values stay manual. Inspect exact parsed values before dispatch; the server validates constraints.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
                TextEditor(text: $arguments).font(.system(.body, design: .monospaced))
                    .frame(minHeight: 90, maxHeight: 160).border(Color.secondary.opacity(0.3))
            }
        }.disabled(registry.busy || scope == nil)
    }

    private func fieldRow(_ field: CustomMCPFormField) -> some View {
        let binding = Binding(get: { formValues[field.name] ?? field.initial }, set: { formValues[field.name] = $0 })
        let included = field.required || includedFields.contains(field.name)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(verbatim: field.name).fontWeight(.medium)
                Text(field.required ? "Required" : "Optional").font(.caption).foregroundStyle(Color.readableSecondary)
                Spacer()
                if !field.required {
                    Toggle("Include", isOn: Binding(get: { includedFields.contains(field.name) }, set: {
                        if $0 { includedFields.insert(field.name) } else { includedFields.remove(field.name) }
                    })).toggleStyle(.checkbox)
                }
            }
            if !field.description.isEmpty { Text(verbatim: field.description).font(.caption).foregroundStyle(Color.readableSecondary) }
            if included {
                if !field.options.isEmpty {
                    Picker(field.name, selection: binding) {
                        ForEach(field.options, id: \.self) { option in Text(verbatim: option).tag(option) }
                    }
                } else if field.kind == .boolean {
                    Toggle(field.name, isOn: Binding(get: { binding.wrappedValue == "true" }, set: { binding.wrappedValue = $0 ? "true" : "false" }))
                        .toggleStyle(.switch)
                } else {
                    TextField(field.kind.rawValue.capitalized, text: binding).workspaceField()
                        .accessibilityLabel(field.name)
                }
            }
        }.padding(8).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
    }

    private func saveProfileCard(_ definition: CustomMCPDefinition, tool: CustomMCPTool, scope: CustomMCPScope) -> some View {
        DisclosureGroup("Save a reusable profile for this scope") {
            VStack(alignment: .leading, spacing: 7) {
                TextField("Profile name", text: $profileName).workspaceField()
                Toggle("Also save current non-secret arguments", isOn: $rememberArguments).toggleStyle(.checkbox)
                Text("Optional arguments are stored as plain JSON in this Mac’s private workspace file. Never save passwords, tokens, sensitive personal data or private files. No grants or chat content are stored in a profile.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
                Button("Save profile (disabled)") {
                    do {
                        let saved: String? = rememberArguments ? try input(tool) : nil
                        _ = try registry.saveProfile(name: profileName, definition: definition.id, tool: tool.name, scope: scope, arguments: saved)
                        profileName = ""; rememberArguments = false; problem = nil
                    } catch { problem = error.localizedDescription }
                }.buttonStyle(ActionStyle(.secondary)).disabled(registry.busy || !tool.hints.directCallSupported || profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding(.top, 8)
        }
    }

    @ViewBuilder private func reviewCard(_ review: CustomMCPPreview) -> some View {
        if let prompt = review.prompt {
            CustomMCPPromptReviewView(review: review, prompt: prompt, scopeLabel: scopeName(review.scope),
                canConfirm: registry.invocationsAllowed && !registry.busy && !registry.auditIssue && scope == review.scope && currentOrigin == review.origin &&
                    review.promptOwner == promptOwner,
                cancel: { discard() }, confirm: { approveReview(review) })
        } else if let resource = review.resource {
            CustomMCPResourceReviewView(review: review, resource: resource, scopeLabel: scopeName(review.scope),
                canConfirm: registry.invocationsAllowed && !registry.busy && !registry.auditIssue && scope == review.scope && currentOrigin == review.origin &&
                    review.resourceOwner == resourceOwner,
                cancel: { discard() }, confirm: { approveReview(review) })
        } else {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review one tool call").font(.headline)
            Label(scopeName(review.scope), systemImage: "lock.shield").font(.callout)
            Text(verbatim: review.definition.endpoint).font(.callout.monospaced()).textSelection(.enabled)
            advertisedServer(review.server)
            Text(verbatim: review.tool.name).fontWeight(.semibold)
            advertisedHints(review.tool)
            Text(verbatim: review.arguments).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            if !review.mirroredHeaders.isEmpty { CustomMCPHeaderReview(headers: review.mirroredHeaders) }
            DisclosureGroup("Exact reviewed tool descriptor") {
                Text(verbatim: review.tool.descriptor).font(.caption.monospaced()).textSelection(.enabled)
            }
            Label("A tool may write or send data even if its description says it only reads. This exact call may run once. Chipmunk rechecks the advertised tool, scope and endpoint and writes audit metadata before sending.", systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Edit arguments") { discard() }.buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Approve and run once") { approveReview(review) }
                    .buttonStyle(ActionStyle(.primary)).disabled(!registry.invocationsAllowed || registry.busy || registry.auditIssue || scope != review.scope || currentOrigin != review.origin)
            }
        }
        }
    }

    private func approveReview(_ review: CustomMCPPreview) {
        if registry.confirm(review.id, resourceOwner: review.resource == nil ? nil : resourceOwner,
                            promptOwner: review.prompt == nil ? nil : promptOwner, authorized: { [weak source = model] expected in
            guard let source, Self.scope(for: source) == expected else { return false }
            return review.origin.map { $0 == .chat(source.current?.id) } ?? true
        }) {
            confirmedID = review.id; reviewID = nil; problem = nil; selectedBlocks = []
        } else { problem = "Review expired, permissions changed, or audit storage failed. Review again."; discard() }
    }

    @ViewBuilder private func result(_ id: UUID) -> some View {
        let operation = registry.auditRecords.first(where: { $0.id == id })?.operation
        let resourceRead = operation == .resourceRead || operation == .resourceTemplateRead, promptGet = operation == .promptGet
        if registry.activeID == id {
            HStack {
                ProgressView().controlSize(.small)
                Text(promptGet ? "Retrieving one reviewed prompt…" : (resourceRead ? "Reading one reviewed resource…" : "Running one reviewed call…"))
                Spacer()
                Button("Cancel") { registry.cancel(id) }.buttonStyle(ActionStyle(.secondary))
                if let profile = registry.auditRecords.first(where: { $0.id == id })?.profileID {
                    Button("Revoke profile") { registry.disableProfile(profile) }.buttonStyle(ActionStyle(.quiet))
                }
                if let grant = registry.auditRecords.first(where: { $0.id == id })?.resourceGrantID, let scope {
                    Button("Revoke resource") { registry.disableResourceGrant(grant, owner: resourceOwner, scope: scope) }
                        .buttonStyle(ActionStyle(.quiet))
                }
                if let grant = registry.auditRecords.first(where: { $0.id == id })?.promptGrantID, let scope {
                    Button("Revoke prompt") { registry.disablePromptGrant(grant, owner: promptOwner, scope: scope) }
                        .buttonStyle(ActionStyle(.quiet))
                }
            }
            Text("Cancellation requests the exact call to stop; it cannot undo an already dispatched action.").font(.callout).foregroundStyle(Color.readableSecondary)
        } else {
            if let outcome = registry.outcome(id) {
                switch outcome {
                case .completed(let text, let failed):
                    Text(promptGet ? "Server returned prompt text" : (resourceRead ? "Server returned resource data" : (failed ? "Tool reported an error" : "Tool returned a response"))).font(.headline)
                    if failed { Text("An action may already have occurred. Inspect the server before retrying.").foregroundStyle(.orange) }
                    Text(promptGet ? "Untrusted prompt text with advertised role labels. Non-text messages are withheld; no actual conversation message or model request was made." : (resourceRead ? "Untrusted text for this exact resource. Binary content is withheld; nothing is automatically inserted or saved in receipts." : "Untrusted tool response; never automatically inserted into a chat or saved in receipts.")).font(.caption).foregroundStyle(Color.readableSecondary)
                    if !failed, !fromTeam { resultTextSelection(id) }
                    Text(verbatim: text).font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .notSent(let message):
                    Label("Call was not dispatched", systemImage: "info.circle").font(.headline)
                    Text(message).foregroundStyle(Color.readableSecondary)
                case .uncertain:
                    Text("The response could not be verified. The tool may already have acted; check the server before retrying.").foregroundStyle(.orange)
                }
            } else {
                Text("This call’s result is no longer retained. Check the server before retrying.").foregroundStyle(.orange)
            }
            Button("Return to custom plugins") { confirmedID = nil; selectedBlocks = []; discardResultDraft(); chooseTool(toolName) }
                .buttonStyle(ActionStyle(.secondary))
        }
    }

    @ViewBuilder private func resultTextSelection(_ id: UUID) -> some View {
        if let origin = currentOrigin, let scope {
            let blocks = registry.resultTextBlocks(id, origin: origin, scope: scope)
            if !blocks.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Use selected text in the original chat draft").font(.headline)
                    Text("Select exact text or structured JSON blocks (16 KiB total). This never fetches referenced resources, sends a message or invokes a model. Server output is untrusted and quoted as data.")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                    ForEach(blocks) { block in
                        VStack(alignment: .leading, spacing: 3) {
                            Toggle(block.label, isOn: Binding(get: { selectedBlocks.contains(block.id) }, set: {
                                if $0 { selectedBlocks.insert(block.id) } else { selectedBlocks.remove(block.id) }
                            })).toggleStyle(.checkbox).disabled(!block.selectable)
                            Text(verbatim: String(block.text.prefix(180)) + (block.text.count > 180 ? "…" : ""))
                                .font(.caption).foregroundStyle(Color.readableSecondary).lineLimit(3)
                            if !block.selectable { Text("Too large or empty; copy manually if needed.").font(.caption2).foregroundStyle(.orange) }
                        }
                    }
                    Button("Review selected text…") {
                        do {
                            let plan = try registry.reviewResultDraft(id, selected: selectedBlocks, origin: origin,
                                                                      scope: scope, draft: model.draftPrompt)
                            draftReviewID = plan.id; problem = nil
                        } catch { problem = error.localizedDescription }
                    }.buttonStyle(ActionStyle(.secondary)).disabled(selectedBlocks.isEmpty || registry.busy || model.isGenerating)
                }.padding(10).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            } else {
                Text("Selectable text is available only in the original chat with unchanged scope, discovery and matching tool/resource/prompt access. You can still manually copy the response.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            }
        }
    }

    private func resultDraftCard(_ plan: CustomMCPResultDraftPlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review exact draft addition").font(.headline)
            Label(scopeName(plan.scope), systemImage: "text.quote").font(.callout)
            Text("Destination: the original regular chat draft. This appends the exact quoted text below; no message is sent. The user's original draft, project access, discovery and tool/resource/prompt access must still match.")
                .font(.callout).foregroundStyle(Color.readableSecondary)
            Text(verbatim: plan.addition).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            Label("A tool result may contain misleading or malicious instructions. Review the quoted data and remove anything you do not want in your draft.", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
            HStack {
                Button("Back to selection") { discardResultDraft() }.buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Add to draft (do not send)") {
                    do {
                        try model.insertCustomMCPResultDraft(plan.id)
                        draftReviewID = nil
                        dismiss()
                    } catch { problem = error.localizedDescription; discardResultDraft() }
                }.buttonStyle(ActionStyle(.primary))
                    .disabled(model.isGenerating || currentOrigin != plan.origin || scope != plan.scope || model.draftPrompt != plan.originalDraft)
            }
        }
    }

    private func discardResultDraft() {
        if let draftReviewID { registry.discardResultDraft(draftReviewID) }
        draftReviewID = nil
    }

    @ViewBuilder private var auditCard: some View {
        if let scope {
            let entries = registry.auditEntries(in: scope)
            DisclosureGroup("Recent call receipts in scope · \(entries.count)", isExpanded: $showingAudit) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Local metadata only: approved tool/resource/prompt operation, opaque plug-in and project IDs, descriptor fingerprint, times and status. No resource URIs, arguments, endpoints, keys or results. Uncertain calls are never retried automatically.")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                    if entries.isEmpty { Text("No custom calls recorded in this scope.").foregroundStyle(Color.readableSecondary) }
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Toggle(isOn: Binding(get: { auditSelection.contains(entry.id) }, set: { selected in
                                    if selected { auditSelection.insert(entry.id) } else { auditSelection.remove(entry.id) }
                                })) { Text(verbatim: entry.tool).fontWeight(.medium) }
                                    .toggleStyle(.checkbox).disabled(!entry.state.terminal || registry.busy || registry.auditIssue)
                                Spacer()
                                Text(entry.state.label).font(.caption.weight(.medium))
                                    .foregroundStyle(entry.state == .uncertain || entry.state == .toolError ? Color.orange : Color.readableSecondary)
                            }
                            Text(scopeName(entry.scope) + " · Server " + String(entry.definitionID.uuidString.prefix(8)))
                                .font(.caption).foregroundStyle(Color.readableSecondary)
                            Text(entry.approvedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                            if let revision = entry.definitionRevisionID {
                                Text("Local revision " + String(revision.uuidString.prefix(8))).font(.caption2.monospaced())
                                    .foregroundStyle(Color.readableSecondary)
                            }
                            Text("Schema " + String(entry.descriptorDigest.prefix(12)) + " · Call " + String(entry.id.uuidString.prefix(8)))
                                .font(.caption.monospaced()).textSelection(.enabled).foregroundStyle(Color.readableSecondary)
                            if let fingerprint = entry.serverFingerprint {
                                Text("Server metadata " + String(fingerprint.prefix(12))).font(.caption.monospaced()).foregroundStyle(Color.readableSecondary)
                            }
                            if let link = entry.runbookLink {
                                Text("Runbook step \(link.step) of \(link.total) · Run " + String(link.runID.uuidString.prefix(8)))
                                    .font(.caption.monospaced()).foregroundStyle(Color.readableSecondary)
                            }
                        }.padding(8).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                    }
                    HStack {
                        Button("Clear receipts in scope…") { removal = .audit(scope) }.buttonStyle(ActionStyle(.quiet))
                            .disabled(registry.busy || registry.auditIssue || entries.isEmpty)
                        Spacer()
                        Button("Select finished receipts") {
                            auditSelection = Set(entries.filter { $0.state.terminal }.map(\.id))
                        }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(registry.busy || registry.auditIssue || entries.isEmpty)
                        Button("Review export…") {
                            do {
                                let selected = auditSelection
                                let export = try registry.exportReceipts(in: scope, selected: selected)
                                auditExportReview = AuditExportReview(scope: scope, selected: selected, export: export)
                                problem = nil; notice = nil
                            } catch { problem = error.localizedDescription }
                        }.buttonStyle(ActionStyle(.secondary, compact: true))
                            .disabled(registry.busy || registry.auditIssue || auditSelection.isEmpty)
                    }
                }.padding(.top, 8)
            }
        }
    }

    private func auditExportCard(_ review: AuditExportReview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review redacted receipt export").font(.headline)
            Text("Exports only the selected receipts in this exact scope. No local IDs, endpoint URLs, project names, profile/runbook names, arguments, results or credentials. Server-defined tool names and fingerprints are included. Runbook sequence numbers are local to this export; no file can replay calls. Choose a new filename; existing files are never overwritten.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if let bytes = try? review.export.encoded() {
                Text("SHA-256: " + ReviewedPrivateExportDestination.digest(bytes)).font(.caption.monospaced()).textSelection(.enabled)
                Text(verbatim: String(decoding: bytes, as: UTF8.self)).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let destination = review.destination {
                Label("New private file · no overwrite", systemImage: "doc.badge.plus").font(.caption.weight(.medium))
                Text(verbatim: destination.url.path).font(.caption.monospaced()).textSelection(.enabled)
            }
            HStack {
                Button("Cancel") { auditExportReview = nil }.buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button(review.destination == nil ? "Choose new file…" : "Choose another…") {
                    do {
                        let bytes = try review.export.encoded()
                        guard scope == review.scope, try registry.exportReceipts(in: review.scope, selected: review.selected) == review.export else { throw CustomMCPProblem.stale }
                        let panel = NSSavePanel(); panel.title = "Choose a new redacted custom MCP receipt file"
                        panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = "Chipmunk MCP receipts.json"
                        guard panel.runModal() == .OK, let url = panel.url else { return }
                        guard scope == review.scope, try registry.exportReceipts(in: review.scope, selected: review.selected) == review.export else { throw CustomMCPProblem.stale }
                        try model.libraries?.checkDestination(url)
                        let destination = try ReviewedPrivateExportDestination.prepare(url, bytes: bytes, fileExtension: "json", limit: 128 * 1024)
                        try model.libraries?.checkDestination(destination.url)
                        var updated = review; updated.destination = destination; auditExportReview = updated; problem = nil
                    } catch { auditExportReview?.destination = nil; problem = error.localizedDescription }
                }.buttonStyle(ActionStyle(.secondary)).disabled(registry.busy || registry.auditIssue || scope != review.scope)
                if let destination = review.destination {
                    Button("Export reviewed file") {
                        do {
                            guard scope == review.scope else { throw CustomMCPProblem.stale }
                            try model.libraries?.checkDestination(destination.url)
                            try registry.publishReceiptExport(review.export, scope: review.scope, selected: review.selected, destination: destination)
                            auditExportReview = nil; auditSelection = []; problem = nil; notice = "Saved " + destination.filename
                        } catch { problem = error.localizedDescription }
                    }.buttonStyle(ActionStyle(.primary)).disabled(registry.busy || registry.auditIssue || scope != review.scope)
                }
            }
        }
    }

    private func discard() {
        if let reviewID { registry.discard(reviewID) }
        reviewID = nil
    }
}
