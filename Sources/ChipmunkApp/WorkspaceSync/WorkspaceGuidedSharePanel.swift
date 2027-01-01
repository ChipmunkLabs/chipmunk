#if os(macOS)
import SwiftUI

struct WorkspaceGuidedSharePanel: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var coding: CodingWorkspace
    @ObservedObject var history: CodingWorkflowRecovery
    @ObservedObject var host: WorkspaceHost
    var showHeading = true
    @State private var recordID: UUID?
    @State private var peerID: UUID?
    @State private var preview: WorkspaceHost.GuidedSharePreview?
    @State private var issue: String?

    private var records: [CodingWorkflowRecoveryRecord] {
        guard !model.resetting, !model.changingProvider, history.issue == nil, let root = coding.root else { return [] }
        return history.reports(in: root)
    }

    var body: some View {
        if host.transport.hosting {
            VStack(alignment: .leading, spacing: 10) {
                if showHeading {
                    Divider()
                    Label("Share guided coding progress", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.headline).accessibilityAddTraits(.isHeader)
                }
                Text("Follow one saved Guided Coding checkpoint on another device. Only fixed phase, recorded step and actual exit/evidence labels are shared. The task goal, command, filters, source paths, output and workflow recovery actions stay on the Mac.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let grant = host.guidedGrant {
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        VStack(alignment: .leading, spacing: 6) {
                            Label(grant.projection.phase.title, systemImage: "lock.shield").font(.subheadline.weight(.medium))
                            let peer = host.transport.devices.first { $0.id == grant.device }
                            Text("To \(peer?.name ?? "Selected device") · \(timeline.date < grant.expires ? "Available" : "Expired")")
                                .font(.caption).foregroundStyle(.secondary)
                            Text("\(grant.projection.events.count) recorded checkpoint event(s)").font(.caption)
                            Text(grant.expires, style: .time).font(.caption).foregroundStyle(.secondary)
                            Button("Withdraw guided progress", role: .destructive) { host.withdrawGuided() }
                                .buttonStyle(.bordered)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
                    }
                }
                if !records.isEmpty && !host.transport.devices.isEmpty {
                    Picker("Checkpoint on this Mac", selection: $recordID) {
                        Text("Choose a checkpoint").tag(UUID?.none)
                        ForEach(records) { item in
                            Text(verbatim: String(item.goal.prefix(100)) + " · " + item.phase.label).tag(Optional(item.id))
                        }
                    }
                    Picker("Paired device", selection: $peerID) {
                        Text("Choose a device").tag(UUID?.none)
                        ForEach(host.transport.devices) { peer in Text(verbatim: peer.name).tag(Optional(peer.id)) }
                    }
                    Button("Review checkpoint progress share…") {
                        guard let recordID, let peer = host.transport.devices.first(where: { $0.id == peerID }) else { return }
                        do { preview = try host.prepareGuidedShare(recordID, with: peer); issue = nil }
                        catch { issue = error.localizedDescription }
                    }.buttonStyle(.bordered)
                        .disabled(!records.contains(where: { $0.id == recordID }) || !host.transport.devices.contains(where: { $0.id == peerID }))
                } else {
                    Text("Open the original project with a saved guided checkpoint and pair a device to share its status.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let issue { Text(issue).font(.callout).foregroundStyle(.orange) }
            }.sheet(item: $preview) { value in
                VStack(alignment: .leading, spacing: 12) {
                    Label("Review live checkpoint status", systemImage: "lock.shield").font(.title2.bold())
                    Text("To: " + value.peerName).font(.headline)
                    Text("This device receives the following fixed status fields and future appended events for this exact checkpoint only. Dispatch attempted does not mean a process remains running. No recovery, restore, execution or approval is provided.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text("Share expires within 15 minutes. Withdraw at any time; changing project or provider or deleting the record ends access. Previously viewed status cannot be recalled.")
                        .font(.caption).foregroundStyle(.secondary)
                    ScrollView {
                        CompanionGuidedProgress(progress: value.projection)
                    }
                    HStack {
                        Button("Cancel") { host.cancelGuidedShare(value.id); preview = nil }.keyboardShortcut(.cancelAction)
                        Spacer()
                        Button("Share live checkpoint progress") {
                            do { try host.confirmGuidedShare(value.id); issue = nil }
                            catch { issue = error.localizedDescription }
                            preview = nil
                        }.buttonStyle(.borderedProminent)
                    }
                }.padding(22).frame(width: 620, height: 560)
                    .onDisappear { host.cancelGuidedShare(value.id) }
            }
            .onChange(of: records.map(\.id)) { ids in if let recordID, !ids.contains(recordID) { self.recordID = nil } }
            .onChange(of: host.transport.devices.map(\.id)) { ids in if let peerID, !ids.contains(peerID) { self.peerID = nil } }
        }
    }
}
#endif
