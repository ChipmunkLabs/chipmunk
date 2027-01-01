#if os(macOS)
import SwiftUI

/// Compact host-side home for every separately reviewed coding disclosure.
struct WorkspaceCodingShareCenter: View {
    enum Kind: String, CaseIterable, Identifiable {
        case edit, review, diagnostics, guided, source, git
        var id: String { rawValue }
        var title: String {
            switch self {
            case .edit: return "Pending edit"
            case .review: return "Code Subagents review"
            case .diagnostics: return "Check diagnostics"
            case .guided: return "Guided checkpoint"
            case .source: return "Source excerpt"
            case .git: return "Git status snapshot"
            }
        }
        var symbol: String {
            switch self {
            case .edit: return "square.and.pencil"
            case .review: return "person.2.wave.2"
            case .diagnostics: return "exclamationmark.bubble"
            case .guided: return "point.3.connected.trianglepath.dotted"
            case .source: return "doc.text"
            case .git: return "point.3.connected.trianglepath.dotted"
            }
        }
        var hint: String {
            switch self {
            case .edit: return "Offer one exact change to a control device."
            case .review: return "Share fixed role progress or a reviewed report."
            case .diagnostics: return "Share selected historical problem rows."
            case .guided: return "Follow one saved workflow’s recorded steps."
            case .source: return "Share a reviewed physical line range."
            case .git: return "Share selected historical changed-path status."
            }
        }
    }
    private struct Active {
        let device: UUID
        let expires: Date
    }
    @ObservedObject var model: ChatViewModel
    @ObservedObject var actions: ProjectActions
    @ObservedObject var coding: CodingWorkspace
    @ObservedObject var host: WorkspaceHost
    @State private var expanded: Kind?
    @State private var issue: String?

    var body: some View {
            VStack(alignment: .leading, spacing: 11) {
                Divider()
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let activeCount = Kind.allCases.filter { active($0, at: timeline.date) != nil }.count
                    VStack(alignment: .leading, spacing: 11) {
                    HStack(alignment: .firstTextBaseline) {
                        Label("Share coding work", systemImage: "lock.shield").font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        Text(activeCount == 0 ? "No active shares" : "\(activeCount) active")
                            .font(.caption.monospacedDigit()).foregroundStyle(activeCount == 0 ? Color.secondary : Color.accentColor)
                    }
                    Text("Choose one item and one paired device. Content or approval is available only under the exact grant you review.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(Kind.allCases) { kind in
                        DisclosureGroup(isExpanded: Binding(get: { expanded == kind },
                            set: { open in
                                if open { expanded = kind } else if expanded == kind { expanded = nil }
                                issue = nil
                            })) {
                            VStack(alignment: .leading, spacing: 8) {
                                Divider()
                                content(kind)
                            }.padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
                        } label: {
                            let sharing = active(kind, at: timeline.date)
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: kind.symbol).font(.title3.weight(.medium))
                                    .foregroundStyle(Color.accentColor).frame(width: 27)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(kind.title).font(.subheadline.weight(.semibold))
                                    Text(kind.hint).font(.caption).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if let sharing {
                                        let peer = host.transport.devices.first(where: { $0.id == sharing.device })
                                        Text("To \(peer?.name ?? "Selected device") · until \(sharing.expires.formatted(date: .omitted, time: .shortened))")
                                            .font(.caption).foregroundStyle(Color.accentColor)
                                    } else if kind == .edit, let request = actions.pending, case .edit = request.action {
                                        Text("Ready for a separate review").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 0)
                                if sharing != nil {
                                    Text("Shared").font(.caption2.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.horizontal, 7).padding(.vertical, 4)
                                        .background(Color.accentColor.opacity(0.1), in: Capsule())
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .tint(Color.accentColor)
                        .padding(12)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityIdentifier("coding-share-" + kind.rawValue)
                    }
                    if activeCount > 0 {
                        Text("Expand the specific shared item to withdraw it. Pairings and Mac tasks remain active.")
                            .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    }
                }
                if let issue { Text(issue).font(.callout).foregroundStyle(.orange) }
            }
            .onChange(of: host.transport.hosting) { if !$0 { expanded = nil; issue = nil } }
    }

    private func active(_ kind: Kind, at now: Date) -> Active? {
        let item: Active?
        switch kind {
        case .edit:
            if let offer = host.offer, let request = actions.pending, request.id == offer.request {
                item = Active(device: offer.device, expires: request.expires)
            } else { item = nil }
        case .review: item = host.reportGrant.map { Active(device: $0.device, expires: $0.expires) }
        case .diagnostics: item = host.diagnosticGrant.map { Active(device: $0.device, expires: $0.expires) }
        case .guided: item = host.guidedGrant.map { Active(device: $0.device, expires: $0.expires) }
        case .source: item = host.sourceGrant.map { Active(device: $0.device, expires: $0.expires) }
        case .git: item = host.gitGrant.map { Active(device: $0.device, expires: $0.expires) }
        }
        guard let item, item.expires > now, host.transport.devices.contains(where: { $0.id == item.device && $0.expires > now }) else { return nil }
        return item
    }

    @ViewBuilder private func content(_ kind: Kind) -> some View {
        switch kind {
        case .edit: editPanel
        case .review: WorkspaceReportSharePanel(model: model, coding: coding, history: model.subagentHistory, host: host, showHeading: false)
        case .diagnostics: WorkspaceDiagnosticSharePanel(model: model, actions: actions, coding: coding, host: host, showHeading: false)
        case .guided: WorkspaceGuidedSharePanel(model: model, coding: coding, history: model.workflowRecovery, host: host, showHeading: false)
        case .source: WorkspaceSourceSharePanel(model: model, coding: coding, host: host, showHeading: false)
        case .git: WorkspaceGitSharePanel(model: model, coding: coding, host: host)
        }
    }

    private var editPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let request = actions.pending, case .edit = request.action {
                Text(verbatim: request.name).font(.caption.monospaced())
                    .fixedSize(horizontal: false, vertical: true)
                Text("Offer only this exact pending patch. The other device can review and decide once, not run checks or approve a different edit. It expires at " + request.expires.formatted(date: .omitted, time: .shortened) + ".")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                let now = Date()
                let eligible = host.transport.devices.filter { $0.access == .control && !$0.isCodingMonitor && $0.expires > now && host.transport.isAuthorized($0) }
                if request.expires <= now {
                    Text("This review expired. Open Code and prepare a fresh exact proposal before sharing.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if eligible.isEmpty {
                    Text("A paired control device is required. Coding-monitor and read-only devices cannot approve edits.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(eligible) { device in
                        Button("Offer to " + device.name) {
                            do { try host.shareEdit(request.id, with: device); issue = nil }
                            catch { issue = error.localizedDescription }
                        }.buttonStyle(.bordered)
                    }
                }
            } else {
                Text("Review a proposed single-file edit in Code first. Only the exact current request can be offered.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if host.offer != nil {
                Button("Withdraw offered edit", role: .destructive) { host.withdraw() }.buttonStyle(.bordered)
            }
        }
    }
}
#endif
