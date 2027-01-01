#if os(macOS)
import SwiftUI

/// Separate, explicit workspace grant; the existing one-item link stays available.
struct WorkspaceDevicePage: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var host: WorkspaceHost
    let back: () -> Void
    private enum LinkMode: CaseIterable {
        case host, join, single
        var title: String {
            switch self { case .host: return "Host workspace"; case .join: return "Join workspace"; case .single: return "Share one item" }
        }
        var icon: String {
            switch self { case .host: return "desktopcomputer"; case .join: return "laptopcomputer.and.arrow.down"; case .single: return "doc.on.doc" }
        }
    }
    @State private var mode = LinkMode.host
    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) {
                    heading
                    Spacer(minLength: 0)
                    tabs.frame(width: 430)
                }
                VStack(alignment: .leading, spacing: 10) {
                    heading
                    tabs
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 10)
            Divider()
            if mode == .host {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let problem = host.issue { Text(problem).foregroundStyle(.orange) }
                        else { DeviceLinkHostView(host: host.transport) }
                        if host.transport.hosting {
                            WorkspaceCodingShareCenter(model: model, actions: model.projectActions, coding: model.coding, host: host)
                        }
                    }.frame(maxWidth: 540).padding(24).frame(maxWidth: .infinity)
                }
            } else if mode == .join { CompanionView(client: model.workspaceClient) }
            else { MacLinkView(model: model, library: model.artifacts, host: model.macHost, peer: model.macPeer, back: back) }
        }.onAppear { host.prepare() }
    }

    private var heading: some View {
        HStack(spacing: 12) {
            Button(action: back) {
                Image(systemName: "chevron.left").font(.system(size: 15, weight: .medium))
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(WorkspaceButtonStyle())
            .help("Back to chat").accessibilityLabel("Back to chat")
            VStack(alignment: .leading, spacing: 2) {
                Text("Device Link").font(.system(size: 17, weight: .semibold))
                Text("Continue where you left off").font(.caption).foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var tabs: some View {
        WorkspaceTabs(options: LinkMode.allCases, selection: $mode, title: { $0.title }, symbol: { $0.icon })
            .accessibilityLabel("Device Link mode")
    }
}

/// Select an exact saved report and one paired peer. The preview is a separate
/// immutable local action; merely selecting a report never creates a grant.
struct WorkspaceReportSharePanel: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var coding: CodingWorkspace
    @ObservedObject var history: ProjectSubagentHistory
    @ObservedObject var host: WorkspaceHost
    var showHeading = true
    @State private var selectedRecord: UUID?
    @State private var selectedPeer: UUID?
    @State private var preview: WorkspaceHost.ReportSharePreview?
    @State private var issue: String?

    private var reports: [ProjectSubagentRecord] {
        guard !model.changingProvider, !model.resetting, history.issue == nil,
              let root = coding.root, let endpoint = model.endpoint else { return [] }
        return history.reports(in: ProjectSubagentScope(root: root, endpoint: endpoint))
    }
    private var chosenReport: ProjectSubagentRecord? { reports.first { $0.id == selectedRecord } }
    private var chosenPeer: DeviceLinkPeer? {
        host.transport.devices.first { $0.id == selectedPeer && host.transport.isAuthorized($0) }
    }

    var body: some View {
        if host.transport.hosting {
            VStack(alignment: .leading, spacing: 12) {
                if showHeading {
                    Divider()
                    Label("Share a code review", systemImage: "person.2.wave.2")
                        .font(.headline).accessibilityAddTraits(.isHeader)
                }
                Text("Share only the selected Code Subagents review with one paired device. It cannot run tools, approve edits or open other reports.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let grant = host.reportGrant {
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        VStack(alignment: .leading, spacing: 7) {
                            Label(grant.mode.title, systemImage: "lock.shield")
                                .font(.subheadline.weight(.semibold))
                            let peer = host.transport.devices.first { $0.id == grant.device }
                            Text("To \(peer?.name ?? "Selected device") · \(timeline.date < grant.expires ? "Available" : "Expired")")
                                .font(.caption).foregroundStyle(.secondary)
                            Text(grant.expires, style: .time).font(.caption).foregroundStyle(.secondary)
                            Button("Withdraw code review share", role: .destructive) { host.withdrawReport() }
                                .buttonStyle(.bordered)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
                    }
                }
                if reports.isEmpty {
                    Text("Open a project and local model with saved Code Subagents reviews to share one here.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if host.transport.devices.isEmpty {
                    Text("Pair a device before sharing a review.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Picker("Code review", selection: $selectedRecord) {
                        Text("Choose a review").tag(UUID?.none)
                        ForEach(reports) { item in
                            Text(verbatim: item.title + " · " + item.status).tag(Optional(item.id))
                        }
                    }
                    Picker("Paired device", selection: $selectedPeer) {
                        Text("Choose a device").tag(UUID?.none)
                        ForEach(host.transport.devices) { peer in
                            Text(verbatim: peer.name + " · " + (peer.access == .read ? "Read" : "Control")).tag(Optional(peer.id))
                        }
                    }
                    if let chosenReport {
                        Text("\(chosenReport.completedCount) of \(chosenReport.results.count) calls completed · " + chosenReport.status)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Button("Review live progress share…") { prepare(.progressOnly) }
                            .buttonStyle(.bordered)
                            .disabled(chosenReport == nil || chosenPeer == nil)
                        Button("Review exact report share…") { prepare(.exactSnapshot) }
                            .buttonStyle(.borderedProminent)
                            .disabled(chosenReport == nil || chosenPeer == nil || chosenReport?.phase == .working)
                        if chosenReport?.phase == .working {
                            Text("During a review, only fixed role progress can be shared. Wait for a finished or interrupted report to preview exact text.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let issue { Text(issue).font(.callout).foregroundStyle(.orange) }
            }.sheet(item: $preview) { reviewed in
                WorkspaceReportShareReview(preview: reviewed) {
                    do { try host.confirmReportShare(reviewed.id); issue = nil }
                    catch { issue = error.localizedDescription }
                    preview = nil
                } cancel: {
                    host.cancelReportShare(reviewed.id); preview = nil
                }.onDisappear { host.cancelReportShare(reviewed.id) }
            }
            .onChange(of: reports.map(\.id)) { ids in if let selectedRecord, !ids.contains(selectedRecord) { self.selectedRecord = nil } }
            .onChange(of: host.transport.devices.map(\.id)) { ids in if let selectedPeer, !ids.contains(selectedPeer) { self.selectedPeer = nil } }
        }
    }

    private func prepare(_ mode: SyncCodingReport.Mode) {
        guard let record = chosenReport, let peer = chosenPeer else { return }
        do { preview = try host.prepareReportShare(record.id, mode: mode, with: peer); issue = nil }
        catch { issue = error.localizedDescription }
    }
}

private struct WorkspaceReportShareReview: View {
    let preview: WorkspaceHost.ReportSharePreview
    let share: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetHeading(icon: "person.2.wave.2", title: "Review code share", detail: "Only the selected paired device")
            Text(verbatim: preview.localTitle).font(.headline)
            Label(preview.peerName + " · " + preview.projection.mode.title, systemImage: "lock.shield")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Color.warmAccent)
            Text(preview.projection.mode == .progressOnly
                 ? "Only the fixed review role names and changing states below will be shared. No task brief, source paths, generated output or model details will leave the Mac."
                 : "Review every exact byte below. This generated report may quote source, reveal paths and include partial/unverified output. It will be readable only by the intended paired device.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let text = preview.projection.snapshot {
                        Text(verbatim: text).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ForEach(preview.projection.workers) { item in
                            HStack {
                                Text(item.role.rawValue).font(.subheadline.weight(.medium))
                                Spacer()
                                Text(item.state.rawValue).foregroundStyle(.secondary)
                            }
                            Divider()
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }.frame(minHeight: 240, idealHeight: 360)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
            Text("The share expires within 15 minutes or earlier if the device pairing expires. Withdraw it at any time. Switching project/provider, removing the report or revoking the device ends access. Previously viewed/copied text cannot be recalled.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Spacer()
                Button(preview.projection.mode == .progressOnly ? "Share live progress" : "Share exact report", action: share)
                    .buttonStyle(.borderedProminent)
            }
        }.padding(22).frame(width: 620)
    }
}

#endif
