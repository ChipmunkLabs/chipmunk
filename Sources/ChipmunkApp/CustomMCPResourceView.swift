import SwiftUI

/// Explicit metadata browsing and independently reviewed resource reads. No
/// URI is navigated to, resolved, fetched directly, or opened from this view.
struct CustomMCPResourcesView: View {
    @ObservedObject var registry: CustomMCPRegistry
    let definition: CustomMCPDefinition
    let owner: UUID
    let scope: CustomMCPScope
    let origin: CustomMCPResultOrigin?
    let authorize: @MainActor () -> Bool
    let reviewed: @MainActor (CustomMCPPreview) -> Void

    @State private var task: Task<Void, Never>?
    @State private var expanded = false
    @State private var templatesOnly = false
    @State private var templateValues: [String: String] = [:]
    @State private var query = ""
    @State private var resourceID = ""
    @State private var issue: String?

    private var catalog: CustomMCPResourceCatalog? {
        registry.resources(owner: owner, definitionID: definition.id, scope: scope, origin: origin)
    }
    private var selected: CustomMCPResourceDescriptor? { catalog?.resources.first(where: { $0.id == resourceID }) }
    private var matches: [CustomMCPResourceDescriptor] {
        guard let catalog else { return [] }
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if search.isEmpty { return catalog.resources }
        return catalog.resources.filter { item in
            item.id == resourceID || (item.name + " " + (item.title ?? "") + " " + item.uri + " " + (item.description ?? "")).localizedStandardContains(search)
        }
    }

    private var selectedTemplate: CustomMCPResourceTemplateDescriptor? { catalog?.templates.first(where: { $0.id == resourceID }) }
    private var templateMatches: [CustomMCPResourceTemplateDescriptor] {
        guard let catalog else { return [] }
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if search.isEmpty { return catalog.templates }
        return catalog.templates.filter { item in
            item.id == resourceID || (item.name + " " + (item.title ?? "") + " " + item.uriTemplate).localizedStandardContains(search)
        }
    }

    var body: some View {
        DisclosureGroup("Browse server resources (text only)", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Browse advertised metadata only. This may reveal private resource names and identifiers. Select a server resource, review its exact identifier, and approve a separate read. Chipmunk never opens the URI directly, follows links, loads icons, or asks a model to select resources.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                Picker("Metadata type", selection: $templatesOnly) {
                    Text("Resources").tag(false)
                    Text("Templates").tag(true)
                }.pickerStyle(.segmented).disabled(registry.busy)
                .onChange(of: templatesOnly) { _ in
                    task?.cancel(); registry.forgetResources(owner: owner)
                    resourceID = ""; query = ""; templateValues = [:]; issue = nil
                }
                HStack {
                    Button(catalog == nil ? "Browse selected catalog…" : "Refresh selected catalog…") { browse() }
                        .buttonStyle(ActionStyle(.secondary)).disabled(registry.busy || registry.runbookActive)
                        .accessibilityIdentifier("custom-mcp-browse-resources")
                    if registry.resourceDiscoveryActive(owner: owner) {
                        ProgressView().controlSize(.small)
                        Button("Stop") { task?.cancel(); registry.forgetResources(owner: owner) }
                            .buttonStyle(ActionStyle(.quiet, compact: true))
                    } else if catalog != nil {
                        Button("Forget catalog") { registry.forgetResources(owner: owner); resourceID = ""; query = ""; templateValues = [:] }
                            .buttonStyle(ActionStyle(.quiet, compact: true))
                    }
                }
                if let catalog {
                    Text(verbatim: "Advertised server: " + catalog.server.displayName + " · MCP " + catalog.server.protocolVersion)
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                    if catalog.excludedCount > 0 {
                        Label("\(catalog.excludedCount) malformed or unsupported resource descriptors withheld.", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if catalog.isTemplateCatalog {
                        templateCatalog(catalog)
                    } else if catalog.resources.isEmpty {
                        Text("No selectable resources were advertised.").font(.caption).foregroundStyle(Color.readableSecondary)
                    } else {
                        TextField("Find a resource by name or identifier", text: $query).workspaceField()
                            .disabled(registry.busy)
                        Picker("Resource", selection: $resourceID) {
                            Text("Choose a resource").tag("")
                            ForEach(matches) { resource in Text(verbatim: resource.title ?? resource.name).tag(resource.id) }
                        }.disabled(registry.busy)
                        if let selected { resourceCard(selected, catalog: catalog) }
                    }
                }
                if let issue { Text(issue).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            }.padding(.top, 8)
        }.onChange(of: catalog?.id) { _ in
            resourceID = ""; query = ""; templateValues = [:]
        }.onChange(of: resourceID) { _ in
            templateValues = selectedTemplate.map { Dictionary(uniqueKeysWithValues: $0.variables.map { ($0, "") }) } ?? [:]
        }.onDisappear { task?.cancel() } // parent owns catalog across review/result navigation
    }

    @ViewBuilder private func templateCatalog(_ catalog: CustomMCPResourceCatalog) -> some View {
        if catalog.templates.isEmpty {
            Text("No supported simple resource templates were advertised.").font(.caption).foregroundStyle(Color.readableSecondary)
        } else {
            TextField("Find a template by name or URI pattern", text: $query).workspaceField().disabled(registry.busy)
            Picker("Template", selection: $resourceID) {
                Text("Choose a template").tag("")
                ForEach(templateMatches) { template in Text(verbatim: template.title ?? template.name).tag(template.id) }
            }.disabled(registry.busy)
            if let selectedTemplate { templateCard(selectedTemplate, catalog: catalog) }
        }
    }

    private func templateCard(_ template: CustomMCPResourceTemplateDescriptor, catalog: CustomMCPResourceCatalog) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(verbatim: template.name).font(.headline)
            Text(verbatim: template.uriTemplate).font(.caption.monospaced()).textSelection(.enabled)
            if let description = template.description {
                Text(verbatim: description).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup("Exact advertised template descriptor (untrusted)") {
                Text(verbatim: template.descriptor).font(.caption.monospaced()).textSelection(.enabled)
            }
            Text("Enter each value manually. Only simple percent-encoded variable expansion is supported; no autocomplete, model input, or automatic resource read.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            ForEach(template.variables, id: \.self) { name in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: name).font(.caption.weight(.medium))
                    TextField("Enter a value", text: Binding(get: { templateValues[name] ?? "" }, set: { templateValues[name] = $0 }))
                        .workspaceField().disabled(registry.busy)
                }
            }
            if let resource = try? template.expanded(templateValues) {
                Text("Exact expanded identifier").font(.caption.weight(.medium))
                Text(verbatim: resource.uri).font(.caption.monospaced()).textSelection(.enabled)
            } else {
                Text("Enter valid values for every variable to review a read.").font(.caption).foregroundStyle(Color.readableSecondary)
            }
            if case .project = scope {
                if let grant = registry.grantForResourceTemplate(template, catalog: catalog) {
                    HStack {
                        Label("Exact template enabled for this session", systemImage: "checkmark.circle").font(.caption)
                        Spacer()
                        Button("Revoke") { registry.disableResourceGrant(grant, owner: owner, scope: scope) }
                            .buttonStyle(ActionStyle(.quiet, compact: true))
                    }
                } else {
                    Button("Enable this exact project template") {
                        do {
                            guard authorize() else { throw CustomMCPProblem.policy }
                            _ = try registry.enableResourceTemplate(template.id, owner: owner, definitionID: definition.id, scope: scope, origin: origin)
                            issue = nil
                        } catch { issue = error.localizedDescription }
                    }.buttonStyle(ActionStyle(.secondary, compact: true))
                        .disabled(!registry.invocationsAllowed || registry.busy || registry.auditIssue || registry.runbookActive)
                }
            }
            Button("Review exact expanded resource read…") {
                do {
                    guard authorize() else { throw CustomMCPProblem.policy }
                    let review = try registry.reviewResourceTemplate(template.id, values: templateValues, owner: owner,
                        definitionID: definition.id, scope: scope, origin: origin)
                    issue = nil; reviewed(review)
                } catch { issue = error.localizedDescription }
            }.buttonStyle(ActionStyle(.secondary)).disabled(!registry.invocationsAllowed || registry.busy || registry.auditIssue || registry.runbookActive ||
                (try? template.expanded(templateValues)) == nil ||
                (scope != .workspace && registry.grantForResourceTemplate(template, catalog: catalog) == nil))
                .accessibilityIdentifier("custom-mcp-review-resource-template")
        }.padding(9).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

    private func resourceCard(_ resource: CustomMCPResourceDescriptor, catalog: CustomMCPResourceCatalog) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(verbatim: resource.name).font(.headline)
            Text(verbatim: resource.uri).font(.caption.monospaced()).textSelection(.enabled)
            if let description = resource.description {
                Text(verbatim: description).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let mimeType = resource.mimeType { Text(verbatim: "Advertised type: " + mimeType).font(.caption).foregroundStyle(Color.readableSecondary) }
            if let size = resource.size { Text("Advertised size: \(size.formatted()) bytes").font(.caption).foregroundStyle(Color.readableSecondary) }
            DisclosureGroup("Exact advertised resource descriptor (untrusted)") {
                Text(verbatim: resource.descriptor).font(.caption.monospaced()).textSelection(.enabled)
            }
            Text("Text from the selected URI only. Binary blocks are withheld; different returned identifiers are rejected. No subscription, templates or direct file/web access.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if case .project = scope {
                if let grant = registry.grantForResource(resource, catalog: catalog) {
                    HStack {
                        Label("Exact resource enabled for this session", systemImage: "checkmark.circle").font(.caption)
                        Spacer()
                        Button("Revoke") { registry.disableResourceGrant(grant, owner: owner, scope: scope) }
                            .buttonStyle(ActionStyle(.quiet, compact: true))
                    }
                } else {
                    Button("Enable this exact project resource") {
                        do {
                            guard authorize() else { throw CustomMCPProblem.policy }
                            _ = try registry.enableResource(resource.id, owner: owner, definitionID: definition.id, scope: scope, origin: origin)
                            issue = nil
                        } catch { issue = error.localizedDescription }
                    }.buttonStyle(ActionStyle(.secondary, compact: true))
                        .disabled(!registry.invocationsAllowed || registry.busy || registry.auditIssue || registry.runbookActive)
                }
            }
            Button("Review exact resource read…") {
                do {
                    guard authorize() else { throw CustomMCPProblem.policy }
                    let review = try registry.reviewResource(resource.id, owner: owner, definitionID: definition.id, scope: scope, origin: origin)
                    issue = nil; reviewed(review)
                } catch { issue = error.localizedDescription }
            }.buttonStyle(ActionStyle(.secondary)).disabled(!registry.invocationsAllowed || registry.busy || registry.auditIssue || registry.runbookActive ||
                (scope != .workspace && registry.grantForResource(resource, catalog: catalog) == nil))
                .accessibilityIdentifier("custom-mcp-review-resource")
        }.padding(9).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

    private func browse() {
        guard !registry.busy, authorize() else { return }
        resourceID = ""; issue = nil
        task = Task {
            defer { task = nil }
            do {
                try await registry.discoverResources(definition.id, owner: owner, scope: scope, origin: origin, templatesOnly: templatesOnly, authorized: authorize)
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}

struct CustomMCPResourceReviewView: View {
    let review: CustomMCPPreview
    let resource: CustomMCPResourceDescriptor
    let scopeLabel: String
    let canConfirm: Bool
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review exact server resource read").font(.headline)
            Label(scopeLabel, systemImage: "lock.shield").font(.callout)
            Text(verbatim: resource.name).font(.callout.weight(.medium))
            if let template = review.resourceTemplate, let values = review.resourceTemplateValues {
                DisclosureGroup("Exact template and entered values") {
                    Text(verbatim: template.descriptor).font(.caption.monospaced()).textSelection(.enabled)
                    ForEach(template.variables, id: \.self) { name in
                        Text(verbatim: name + " = " + (values[name] ?? "")).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
            }
            Text("Exact identifier sent to the local plugin").font(.caption.weight(.medium))
            Text(verbatim: resource.uri).font(.callout.monospaced()).textSelection(.enabled)
            Text("Local endpoint (the only HTTP destination)").font(.caption.weight(.medium))
            Text(verbatim: review.definition.endpoint).font(.caption.monospaced()).textSelection(.enabled)
            Text(verbatim: "Advertised server: " + review.server.displayName + " · MCP " + review.server.protocolVersion)
                .font(.caption).foregroundStyle(Color.readableSecondary)
            if review.definition.mode == .stateless2026 {
                Text("Exact modern wire header").font(.caption.weight(.medium))
                Text(verbatim: "Mcp-Name: " + CustomMCPModernHeaders.encode(resource.uri))
                    .font(.caption.monospaced()).textSelection(.enabled)
            }
            DisclosureGroup("Exact advertised resource descriptor") {
                Text(verbatim: resource.descriptor).font(.caption.monospaced()).textSelection(.enabled)
            }
            Label("A resource read may reveal private data, and a local server may not behave as advertised. One approval applies only to this exact URI. Chipmunk rechecks the current catalog and scope, then durably records the dispatch. It never fetches the URI directly or sends the returned text to a model.",
                  systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Back to catalog", action: cancel).buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Approve this read once", action: confirm).buttonStyle(ActionStyle(.primary)).disabled(!canConfirm)
                    .accessibilityIdentifier("custom-mcp-confirm-resource")
            }
        }
    }
}
