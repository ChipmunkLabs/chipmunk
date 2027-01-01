import SwiftUI

/// One observable client owns the connection and its one focused document.
/// Paths retain identifiers only. Back navigation reopens the host's copy.
struct CompanionView: View {
    @ObservedObject var client: WorkspaceClient
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(spacing: 0) {
            if let message = client.issue {
                HStack {
                    Label(message, systemImage: "exclamationmark.circle")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { client.clearIssue() } label: {
                        Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Dismiss message")
                }
                .padding(.leading, 16).padding(.vertical, 4).font(.callout)
                .background(Color.orange.opacity(0.14))
            }
            if client.connected {
                CompanionWorkspace()
                    .environmentObject(client)
                    .id(client.link.peer?.id)
            } else {
                CompanionPairing(client: client, link: client.link)
            }
        }
        .background(Color.companionPaper.ignoresSafeArea())
        .tint(.companionAccent)
        .onAppear { client.setActive(phase == .active) }
        .onChange(of: phase) { client.setActive($0 == .active) }
        .onDisappear { client.setActive(false) }
    }
}

enum CompanionPage: Hashable {
    case area(SyncArea)
    case item(SyncRef)
    case match(SyncRef, String, String)
    case search
    case form(SyncAction, SyncRef?, String)
    case connection
    case recovery

    var target: SyncRef? {
        switch self {
        case .item(let ref), .match(let ref, _, _): return ref
        case .form(_, let ref, _): return ref
        default: return nil
        }
    }
}

@MainActor
final class CompanionNavigation: ObservableObject {
    @Published var path: [CompanionPage] = []
    @Published var notice: String?

    func open(_ ref: SyncRef) {
        if let index = path.firstIndex(of: .item(ref)) {
            path = Array(path.prefix(through: index))
        } else {
            path.append(.item(ref))
        }
    }

    func openSearch() {
        if let index = path.firstIndex(of: .search) {
            path = Array(path.prefix(through: index))
        } else { path.append(.search) }
    }

    func openMatch(_ ref: SyncRef, blockID: String, revision: String) {
        let page = CompanionPage.match(ref, blockID, revision)
        if let index = path.firstIndex(of: page) { path = Array(path.prefix(through: index)) }
        else { path.append(page) }
    }

    func openRecovery() {
        if let index = path.firstIndex(of: .recovery) {
            path = Array(path.prefix(through: index))
        } else { path.append(.recovery) }
    }

    func form(_ action: SyncAction, for doc: SyncDocument? = nil) {
        path.append(.form(action, doc?.ref, doc?.revision ?? ""))
    }

    /// Apply only the exact action the user reviewed. The host checks the
    /// revision a second time across the network boundary.
    @discardableResult
    func submit(_ command: SyncCommand, using client: WorkspaceClient) async -> Bool {
        guard client.canAct, command.matches(client.document, catalog: client.catalog) else {
            notice = "This action changed or is no longer available. Review the latest copy on the Mac."
            return false
        }
        let origin = path
        let ok = await client.perform(command)
        guard ok, path == origin else { return false }
        if case .form = path.last { path.removeLast() }
        if let ref = client.document?.ref, ref != path.last?.target { open(ref) }
        return true
    }
}

extension SyncCommand {
    func matches(_ document: SyncDocument?, catalog: SyncCatalog, at now: Date = Date()) -> Bool {
        if action.creates { return target == nil && catalog.actions.contains(action) }
        guard let document, document.ref == target, document.revision == revision,
              document.actions.contains(action) else { return false }
        if action == .edit {
            guard document.completeEditableBody != nil else { return false }
        }
        if action == .restoreVersion {
            guard let option, !revision.isEmpty, !document.entry.flags.contains(.partial),
                  document.blocks.contains(where: { $0.id == option && $0.kind == .version && !$0.flags.contains(.partial) }) else { return false }
        }
        if action == .approve || action == .decline {
            guard document.activeApproval(at: now) != nil else { return false }
            if action == .approve {
                // Only the exact offered patch and approval completeness
                // control this decision. A historical, unrelated partial
                // receipt link must not disable the exact full diff.
                let diffs = document.blocks.filter { $0.kind == .diff }
                guard !document.entry.flags.contains(.partial), diffs.count == 1,
                      let patch = diffs.first, !patch.flags.contains(.partial), !patch.text.isEmpty else { return false }
            }
        }
        return true
    }
}

extension SyncDocument {
    /// The live offer is an exact, expiring host grant. A catalog hint or a
    /// nonempty patch alone never authorizes approving or rejecting an edit.
    func activeApproval(at now: Date) -> SyncBlock? {
        guard ref.area == .code, !revision.isEmpty else { return nil }
        let offers = blocks.filter { $0.kind == .approval }
        guard offers.count == 1, let offer = offers.first,
              UUID(uuidString: offer.id) != nil, let expires = offer.date, expires > now,
              !offer.flags.contains(.partial),
              ref.id == "main" || ref.id == "offer:" + offer.id else { return nil }
        return offer
    }

    var completeEditableBody: String? {
        let bodies = blocks.filter { $0.kind == .body }
        guard !revision.isEmpty, !entry.flags.contains(.partial), bodies.count == 1,
              let body = bodies.first, !body.flags.contains(.partial) else { return nil }
        return body.text
    }

    func command(_ action: SyncAction, text: String = "", option: String? = nil) -> SyncCommand {
        SyncCommand(action: action, target: ref, revision: revision, text: text, option: option)
    }
}

extension WorkspaceClient {
    var canAct: Bool { online && control && !loading && !busy && pending == nil }
}

private struct CompanionWorkspace: View {
    @EnvironmentObject private var client: WorkspaceClient
    @StateObject private var navigation = CompanionNavigation()

    var body: some View {
        VStack(spacing: 0) {
            status
            NavigationStack(path: $navigation.path) {
                CompanionHome()
                    .navigationDestination(for: CompanionPage.self) { page in
                        switch page {
                        case .connection:
                            CompanionConnection(client: client, link: client.link)
                        case .recovery:
                            CompanionRecovery()
                        case .area(let area):
                            if area == .inbox { CompanionInbox().companionTitle(area.title) }
                            else { CompanionLibrary(area: area).companionTitle(area.title) }
                        case .item(let ref):
                            CompanionItem(ref: ref).id(ref)
                        case .match(let ref, let blockID, let revision):
                            CompanionItem(ref: ref, initialBlockID: blockID, initialMatchRevision: revision)
                                .id(CompanionPage.match(ref, blockID, revision))
                        case .search:
                            CompanionSearch()
                        case .form(let action, let ref, let revision):
                            CompanionForm(action: action, ref: ref, revision: revision)
                        }
                    }
            }
        }
        .environmentObject(navigation)
        .task(id: navigation.path.last?.target) {
            if let target = navigation.path.last?.target {
                if target != client.document?.ref { await client.open(target) }
            } else {
                client.closeDocument()
            }
        }
        .alert("Check this action", isPresented: Binding(
            get: { navigation.notice != nil }, set: { if !$0 { navigation.notice = nil } }
        )) { Button("OK") {} } message: { Text(navigation.notice ?? "") }
    }

    @ViewBuilder private var status: some View {
        if !client.online {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label(client.codingMonitor ? "Offline · Live coding hidden" : "Offline · Showing last sync", systemImage: "wifi.slash")
                    if let contact = client.lastHostResponse {
                        Text("Last host response: \(contact.formatted())")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("No verified response on this connection yet.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Reconnect") { Task { await client.retryConnection() } }
                    .disabled(client.loading || client.busy)
            }
            .font(.callout).padding(12).background(Color.orange.opacity(0.13))
        }
        if let pending = client.pending, !client.busy {
            HStack(alignment: .center, spacing: 10) {
                Label("Unconfirmed: \(pending.action.label)", systemImage: "clock.badge.exclamationmark")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Review") { navigation.openRecovery() }
                    .buttonStyle(.bordered).accessibilityIdentifier("review-pending-action")
            }
            .font(.callout).padding(12).background(Color.companionAccent.opacity(0.12))
        }
    }

}


/// Display the immutable outbox operation, never compose a new command from
/// whichever workspace item is currently open. Receipt checks use the existing
/// mutation ID without replaying its action.
struct CompanionRecoveryField: Identifiable, Equatable {
    let label: String
    let value: String
    var id: String { label }
}

extension SyncCommand {
    var recoveryFields: [CompanionRecoveryField] {
        var fields = [CompanionRecoveryField(label: "Action", value: action.label),
                      .init(label: "Requested at", value: created.formatted()),
                      .init(label: "Operation ID", value: id.uuidString)]
        if let target {
            fields.append(.init(label: "Target area", value: target.area.title))
            fields.append(.init(label: "Target ID", value: target.id))
        } else if action.creates { fields.append(.init(label: "Target", value: "New item")) }
        if !title.isEmpty { fields.append(.init(label: "Title", value: title)) }
        if let projectID { fields.append(.init(label: "Project ID", value: projectID)) }
        if let modelID { fields.append(.init(label: "Model", value: modelID)) }
        if let option { fields.append(.init(label: "Option", value: option)) }
        if let date { fields.append(.init(label: "Scheduled for", value: date.formatted())) }
        if !revision.isEmpty { fields.append(.init(label: "Reviewed revision", value: revision)) }
        return fields
    }
}

private struct CompanionRecovery: View {
    @EnvironmentObject private var client: WorkspaceClient
    @EnvironmentObject private var navigation: CompanionNavigation
    @State private var pendingToDismiss: UUID?
    @State private var draftToDiscard: SyncRef?
    @State private var backup: CompanionLocalRecoverySnapshot?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                connection
                pending
                recentViews
                drafts
            }
            .companionPage()
        }
        .background(Color.companionPaper.ignoresSafeArea())
        .companionTitle("Recovery")
        .sheet(item: $backup) { snapshot in
            CompanionLocalRecoverySheet(snapshot: snapshot).environmentObject(client)
        }
        .confirmationDialog("Dismiss this pending action?", isPresented: Binding(
            get: { pendingToDismiss != nil }, set: { if !$0 { pendingToDismiss = nil } }
        ), titleVisibility: .visible, presenting: pendingToDismiss) { id in
            Button("Dismiss", role: .destructive) { client.dismissPending(id) }
        } message: { _ in
            Text("The action may already have happened. Check the Mac before repeating it to avoid a duplicate. Dismissing does not undo it.")
        }
        .confirmationDialog("Discard this local draft?", isPresented: Binding(
            get: { draftToDiscard != nil }, set: { if !$0 { draftToDiscard = nil } }
        ), titleVisibility: .visible, presenting: draftToDiscard) { ref in
            Button("Discard local draft", role: .destructive) { client.discardRecoveryDraft(for: ref) }
        } message: { _ in
            Text("Removes only the device-local draft. It does not erase or change anything on the Mac.")
        }
    }

    private var connection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(client.online ? "Mac reachable" : "Mac offline", systemImage: client.online ? "checkmark.circle" : "wifi.slash")
                .font(.headline)
            if let date = client.lastHostResponse {
                Text("Last host response: \(date.formatted())").font(.callout).foregroundStyle(.secondary)
            } else {
                Text("This connection has not received a verified response yet.").font(.callout).foregroundStyle(.secondary)
            }
            Text(client.link.remembered
                 ? "Saved pairing. Drafts and unresolved operation IDs are stored locally in encrypted form. Reconnecting checks the Mac's receipt; it does not resend pending work."
                 : "Temporary pairing. Drafts and unresolved actions live only in memory. Before disconnecting or quitting, check whether each operation already happened on the Mac.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(client.online ? "Refresh connection" : "Reconnect") { Task { await client.retryConnection() } }
                .buttonStyle(.bordered).disabled(client.busy || client.loading)
        }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
    }

    @ViewBuilder private var pending: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pending action").font(.headline)
            if let command = client.pending {
                Text(client.busy ? "Waiting for a response…" : (client.pendingResolutionNote ?? "The Mac has not confirmed this operation."))
                    .font(.callout.weight(.medium)).foregroundStyle(Color.companionAccent)
                ForEach(command.recoveryFields) { field in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(field.label).font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: field.value).font(.callout).textSelection(.enabled)
                    }
                }
                if !command.text.isEmpty {
                    DisclosureGroup("Inspect exact submitted text") {
                        Text(verbatim: command.text).font(.callout).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if [.edit, .send, .newArtifact, .newSchedule].contains(command.action) {
                    Text("Submitted text is empty.").font(.callout).foregroundStyle(.secondary)
                }
                if [.send, .edit, .newArtifact, .newSchedule].contains(command.action) {
                    Button {
                        if let value = client.captureLocalPendingTextRecovery() { backup = value }
                        else { navigation.notice = "This pending text is no longer available. Review the current recovery state." }
                    } label: { Label("Review full pending text backup", systemImage: "tray.and.arrow.up") }
                        .buttonStyle(.bordered).accessibilityIdentifier("review-pending-text-backup")
                }
                Text("Check receipt only asks for this operation's result. It never sends the action again.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button(client.online ? "Check receipt" : "Reconnect and check receipt") {
                    Task {
                        if client.online { await client.reconcile() }
                        else { await client.retryConnection() }
                    }
                }.buttonStyle(.borderedProminent).disabled(client.busy || client.loading)
                    .accessibilityIdentifier("check-pending-receipt")
                Button("Dismiss after inspecting the Mac", role: .destructive) { pendingToDismiss = command.id }
                    .disabled(client.busy).buttonStyle(.bordered)
            } else {
                Label("No unconfirmed actions", systemImage: "checkmark.seal")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
    }

    private var recentViews: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Offline reading").font(.headline)
            Toggle("Keep recently opened items in memory", isOn: Binding(
                get: { client.keepRecentViews }, set: { client.setKeepRecentViews($0) }
            )).toggleStyle(.switch)
            Text("Recent copies: \(client.recentViewCount) of 4. The phone keeps completed items in memory until disconnect or quit, not on disk. Review patches and incomplete work are excluded, and offline copies can't execute actions. Turning this off clears the copies now.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
    }

    private var drafts: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Device-local drafts (\(client.draftReferences.count))").font(.headline)
            if client.draftReferences.isEmpty {
                Text("No saved drafts on this device.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(client.draftReferences, id: \.key) { ref in
                let text = client.draft(for: ref)
                let title = client.catalog.entries.first { $0.ref == ref }?.title ?? ref.area.title
                VStack(alignment: .leading, spacing: 7) {
                    Text(verbatim: title).font(.callout.weight(.medium))
                    Text("\(ref.area.title) · \(text.utf8.count) bytes").font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: ref.id).font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    DisclosureGroup(text.isEmpty ? "Empty draft" : "Review draft text") {
                        // Keep the recovery list responsive for very large
                        // drafts. The item editor always exposes the full text.
                        Text(verbatim: String(text.prefix(8_000))).font(.callout).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if text.count > 8_000 {
                            Text("Preview truncated. Open the item to review the full draft.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button {
                        if let value = client.captureLocalDraftRecovery(ref) { backup = value }
                        else { navigation.notice = "This local draft is no longer available. Review the current recovery state." }
                    } label: { Label("Review full local draft backup", systemImage: "tray.and.arrow.up") }
                        .buttonStyle(.bordered).accessibilityIdentifier("review-local-draft-backup")
                    HStack {
                        Button("Open item") { navigation.open(ref) }.buttonStyle(.bordered)
                        Spacer()
                        Button("Discard", role: .destructive) { draftToDiscard = ref }.buttonStyle(.bordered)
                            .disabled(client.pending?.target == ref || client.busy)
                    }
                    Divider()
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
    }
}

private struct CompanionHome: View {
    @EnvironmentObject private var client: WorkspaceClient
    @EnvironmentObject private var navigation: CompanionNavigation
    @State private var tab = SyncArea.chats
    private let areas: [SyncArea] = [.chats, .artifacts, .code, .inbox, .settings]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { navigation.path.append(.connection) } label: {
                    HStack(spacing: 12) {
                        CompanionMark(size: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: client.link.hostName ?? "Mac")
                                .font(.headline).lineLimit(1)
                            Text(!client.online ? "Offline" : client.codingMonitor ? "Coding monitor · read only" : client.control ? "Connected" : "Read only")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if client.loading || client.busy { ProgressView().controlSize(.small) }
                        Image(systemName: "slider.horizontal.3").foregroundStyle(Color.companionAccent)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens connection settings")
                Button { navigation.openSearch() } label: {
                    Label(client.codingMonitor ? "Search coding activity" : "Search workspace", systemImage: "magnifyingglass")
                        .labelStyle(.iconOnly).font(.title3.weight(.medium))
                        .foregroundStyle(Color.companionAccent)
                        .frame(width: 44, height: 44)
                        .background(Color.companionAccent.opacity(0.10), in: Circle())
                }.buttonStyle(.plain)
                    .accessibilityIdentifier("companion-search")
            }.padding(.horizontal, 20).padding(.vertical, 8)
            if client.codingMonitor {
                CompanionLibrary(area: .code)
            } else {
            #if os(iOS)
            TabView(selection: $tab) {
                ForEach(areas) { area in
                    content(area)
                        .tabItem { Label(name(area), systemImage: area == .settings ? "ellipsis" : area.symbol) }
                        .badge(area == .inbox ? unread : 0).tag(area)
                }
            }
            #else
            CompactWorkspaceTabs(label: "Workspace", options: areas, selection: $tab, title: name,
                                 symbol: { $0 == .settings ? "ellipsis" : $0.symbol })
                .padding(.horizontal, 18).frame(maxWidth: .infinity, alignment: .leading)
            content(tab).id(tab)
            #endif
            }
        }
        .background(Color.companionPaper.ignoresSafeArea())
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
    }

    private func name(_ area: SyncArea) -> String {
        area == .settings ? "More" : area.title
    }

    private var unread: Int {
        guard client.online else { return 0 }
        return CompanionInboxIndex(catalog: client.catalog, drafts: client.draftReferences).badgeCount
    }

    @ViewBuilder private func content(_ area: SyncArea) -> some View {
        if area == .settings { CompanionMore() }
        else if area == .inbox { CompanionInbox() }
        else { CompanionLibrary(area: area) }
    }
}
