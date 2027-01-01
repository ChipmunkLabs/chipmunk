import SwiftUI

struct MacEditSharing: View {
    @ObservedObject var host: MacHost
    let item: ProjectActions.Request
    @State private var selected: MacHost.Device?
    @State private var problem: String?

    var body: some View {
        if host.writable, case .chat(let id) = host.target, id == item.session, !host.devices.isEmpty {
            if let review = host.review ?? host.decidingReview, review.request == item.id,
               let peer = host.devices.first(where: { $0.id == review.device }) {
                Button("Withdraw from \(peer.name)") {
                    host.withdrawEdit(review.offer.id)
                }.buttonStyle(ActionStyle(.secondary, compact: true)).lineLimit(1).help("Keep this review on the host only")
            } else {
                Menu {
                    ForEach(host.devices) { peer in
                        Button("\(peer.name) · \(peer.id.uuidString.prefix(6))") { selected = peer }
                    }
                } label: { Label("Ask a paired Mac", systemImage: "laptopcomputer") }
                    .menuStyle(.borderlessButton).fixedSize().disabled(host.decidingReview != nil)
                    .confirmationDialog("Share this one edit?", isPresented: Binding(
                        get: { selected != nil }, set: { if !$0 { selected = nil } }
                    ), titleVisibility: .visible, presenting: selected) { device in
                        Button("Share with \(device.name)") {
                            do { try host.shareEdit(item.id, with: device.id) }
                            catch { problem = error.localizedDescription }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: { device in
                        Text("\(device.name) · \(device.id.uuidString.prefix(6)) will see the folder name, file path and entire diff, including unchanged lines. That Mac may apply or decline this edit once before it expires. You can still decide here.")
                    }
                    .alert("Couldn’t share this edit", isPresented: Binding(
                        get: { problem != nil }, set: { if !$0 { problem = nil } }
                    )) { Button("OK") { problem = nil } } message: { Text(problem ?? "") }
            }
        }
    }
}

struct LinkedEditNotice: View {
    @ObservedObject var peer: MacPeer
    @State private var reviewing: MacWire.EditOffer?
    @State private var dismissed: UUID?

    var body: some View {
        Group {
            if let item = peer.view?.edit {
                HStack {
                    Label(item.filename, systemImage: "doc.badge.gearshape").font(.callout.weight(.semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Review edit…") { reviewing = item }.buttonStyle(ActionStyle(.primary, compact: true))
                        .disabled(!peer.online)
                }
                .padding(12).background(Color.warmAccent.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            } else if let outcome = peer.view?.outcome, outcome.id != dismissed {
                HStack(spacing: 9) {
                    Label(outcome.status.rawValue, systemImage: outcome.status == .applied ? "checkmark.circle" : "info.circle")
                        .font(.callout)
                    Spacer()
                    Button { dismissed = outcome.id } label: { Image(systemName: "xmark") }
                        .buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("Dismiss review outcome")
                }
            }
        }
        .sheet(item: $reviewing) { item in
            PairedEditSheet(peer: peer, item: item)
        }
        .onChange(of: peer.view?.edit?.id) { id in
            if id != reviewing?.id { reviewing = nil }
        }
    }
}

struct PairedEditSheet: View {
    @ObservedObject var peer: MacPeer
    let item: MacWire.EditOffer
    @Environment(\.dismiss) private var dismiss
    @State private var patch: ReviewPatch?
    @State private var confirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            SheetHeading(icon: "doc.badge.gearshape", title: "Review an edit on \(peer.view?.host ?? "the host")",
                         detail: "\(item.project) · \(item.filename)")
            if let patch {
                DiffViewer(files: patch.files).clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                Text("The diff couldn’t be displayed. Ask the host to review it locally.").foregroundStyle(.orange)
                Spacer()
            }
            if let issue = peer.issue { Text(issue.localizedDescription).font(.callout).foregroundStyle(.orange) }
            TimelineView(.periodic(from: .now, by: 1)) { tick in
                let expired = tick.date >= item.expires
                VStack(alignment: .leading, spacing: 11) {
                    Text(expired ? "This request expired." :
                        "One edit on the host · Expires \(item.expires.formatted(date: .omitted, time: .standard))")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                    HStack {
                        Button("Close") { dismiss() }.buttonStyle(ActionStyle(.quiet)).keyboardShortcut(.cancelAction)
                        Spacer()
                        HStack {
                            Button("Decline") { answer(false) }.buttonStyle(ActionStyle(.secondary))
                            Button("Apply on host…") { confirm = true }.buttonStyle(ActionStyle(.primary))
                                .disabled(patch == nil)
                        }.disabled(expired || !peer.online || peer.working || peer.view?.edit != item)
                    }
                }
            }
        }
        .padding(22).frame(width: 682, height: 465)
        .onAppear { patch = try? ReviewPatch(item.patch) }
        .confirmationDialog("Apply this edit on the host?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Apply once") { answer(true) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The host will check \(item.filename) again before replacing it. Only this edit is authorized.") }
    }

    private func answer(_ value: Bool) {
        guard !value || patch != nil else { return }
        Task { await peer.respond(to: item, approve: value) }
    }
}
