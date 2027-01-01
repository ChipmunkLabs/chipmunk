import SwiftUI
import ChipmunkCore

/// Private identity used only to invalidate a reference when its project,
/// folder or local-only policy changes. The folder contents are never read.
struct ReferenceChatScope: Equatable {
    let project: ChatProjects.Project?
    let standaloneFolder: ProjectFolder?

    init?(projects: ChatProjects, sessionID: String) {
        guard projects.valid else { return nil }
        project = projects.project(for: sessionID)
        standaloneFolder = project == nil ? projects.folder(for: sessionID) : nil
    }

    var display: String {
        if let project { return project.name + (project.localOnly == true ? " · Local only" : "") }
        return standaloneFolder == nil ? "Outside projects" : "Linked folder chat"
    }
}

struct ReferenceChatSnapshot {
    let sessionID: String
    let title: String
    let updatedAt: Date
    let scope: ReferenceChatScope
    let messages: [ChatMessage]

    init(session: Session, scope: ReferenceChatScope) {
        sessionID = session.id
        let suggested = session.messages.first(where: { $0.role == .user }).map { TranscriptOutlineEntry.preview($0.content) }
        title = session.title == "New session" || session.title.isEmpty ? (suggested ?? "Untitled chat") : session.title
        updatedAt = session.updatedAt
        self.scope = scope
        messages = session.messages
    }
}

enum ReferenceChatIssue: String, LocalizedError {
    case unavailable = "This conversation is no longer available in the current library."
    case changed = "The library, account, or conversation scope changed. Refresh explicitly to view the saved chat."
    case wrongID = "The loaded conversation does not match this reference."
    var errorDescription: String? { rawValue }
}

/// One independent snapshot, with a request token that prevents a delayed
/// read from repopulating a cleared or invalidated reference window.
@MainActor
final class ReferenceChatState: ObservableObject {
    let sessionID: String
    @Published private(set) var snapshot: ReferenceChatSnapshot?
    @Published private(set) var loading = false
    @Published private(set) var notice: String?
    @Published private(set) var revision = UUID()
    private var request: UUID?

    init(sessionID: String) { self.sessionID = sessionID }

    func refresh(_ load: () async throws -> ReferenceChatSnapshot) async {
        guard !loading else { return }
        let token = UUID()
        request = token
        loading = true
        snapshot = nil
        notice = nil
        revision = UUID()
        do {
            let result = try await load()
            try Task.checkCancellation()
            guard request == token else { return }
            guard result.sessionID == sessionID else { throw ReferenceChatIssue.wrongID }
            snapshot = result
            loading = false
            request = nil
            revision = UUID()
        } catch {
            guard request == token else { return }
            invalidate(error is CancellationError ? "Reference cleared. Refresh to view the saved chat." : error.localizedDescription)
        }
    }

    func invalidate(_ reason: String) {
        request = nil
        snapshot = nil
        loading = false
        notice = reason
        revision = UUID()
    }
}

private struct ReferenceWindowKey: FocusedValueKey { typealias Value = Bool }
extension FocusedValues {
    var isReferenceChatWindow: Bool? {
        get { self[ReferenceWindowKey.self] }
        set { self[ReferenceWindowKey.self] = newValue }
    }
}

private struct ReferenceFindRequest: Hashable {
    let revision: UUID
    let term: String
}

private struct ReferenceAccessStamp: Equatable {
    let resetEpoch: Int
    let resetting: Bool
    let changingProvider: Bool
    let endpoint: LocalAPIEndpoint?
    let keyPresent: Bool
    let accounts: [CloudProvider: UUID]
    let savedKeys: [CloudProvider: UUID]
    let scope: ReferenceChatScope?
}

/// Native side-by-side local reference. Never selects an editable chat, sends
/// a message, changes provider/account settings, or reads an unsent draft.
struct ReferenceChatWindow: View {
    static let windowID = "chat-reference"
    @ObservedObject private var model: ChatViewModel
    // Observe opaque IDs only for invalidation, not credentials or transport.
    @ObservedObject private var accounts: CloudAccounts
    @StateObject private var state: ReferenceChatState
    @AppStorage("accentTheme") private var theme = WorkspaceTheme.chipmunk
    @AppStorage(WorkspaceReadingSize.key) private var reading = WorkspaceReadingSize.standard
    @State private var findOpen = false
    @State private var query = ""
    @State private var selection = TranscriptFindSelection()
    @State private var appliedFind: ReferenceFindRequest?
    @State private var findBusy = false
    @FocusState private var findFocused: Bool

    init(model: ChatViewModel, sessionID: String) {
        self.model = model
        self.accounts = model.accounts
        _state = StateObject(wrappedValue: ReferenceChatState(sessionID: sessionID))
    }

    private var available: Bool { model.sessions.contains(where: { $0.id == state.sessionID }) }
    private var canRefresh: Bool {
        available && !model.resetting && !model.changingProvider && !model.branchingChat && model.projects.valid
    }
    private var access: ReferenceAccessStamp {
        .init(resetEpoch: model.resetEpoch, resetting: model.resetting, changingProvider: model.changingProvider,
              endpoint: model.endpoint, keyPresent: model.hasAPIKey, accounts: accounts.connections.mapValues(\.id),
              savedKeys: accounts.savedKeys, scope: ReferenceChatScope(projects: model.projects, sessionID: state.sessionID))
    }
    private var canFind: Bool { !(state.snapshot?.messages.isEmpty ?? true) }
    private var findRequest: ReferenceFindRequest? {
        guard canFind, findOpen else { return nil }
        return ReferenceFindRequest(revision: state.revision, term: query.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    private var canNavigate: Bool { findOpen && !findBusy && appliedFind == findRequest && selection.selected != nil }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let snapshot = state.snapshot {
                if findOpen { findBar; Divider() }
                transcript(snapshot)
            } else {
                placeholder
            }
        }
        .frame(minWidth: 380, minHeight: 340)
        .background(WorkspaceBackground())
        .environment(\.workspaceTheme, theme)
        .tint(theme.tint)
        .navigationTitle(state.snapshot?.title ?? "Chat reference")
        .focusedSceneValue(\.isReferenceChatWindow, true)
        .focusedSceneValue(\.transcriptFindCommands, TranscriptFindCommands(
            find: { beginFind() }, next: { step(forward: true) }, previous: { step(forward: false) },
            canFind: canFind, canNavigate: canNavigate))
        .task {
            if canRefresh { await state.refresh { try await model.referenceChatSnapshot(id: state.sessionID) } }
            else { state.invalidate(ReferenceChatIssue.unavailable.localizedDescription) }
        }
        .task(id: findRequest) { await search(findRequest) }
        .onChange(of: available) { if !$0 { invalidate(.unavailable) } }
        .onChange(of: access) { _ in invalidate(.changed) }
        .onDisappear { state.invalidate("Reference closed.") }
    }

    private var placeholder: some View {
        VStack(spacing: 10) {
            if state.loading { ProgressView().controlSize(.large) }
            else { Image(systemName: "rectangle.on.rectangle").font(.system(size: 35)).foregroundStyle(Color.readableSecondary) }
            Text(state.loading ? "Loading saved conversation…" : "No saved conversation displayed").font(.headline)
            if let notice = state.notice { Text(notice).font(.callout).foregroundStyle(Color.readableSecondary).multilineTextAlignment(.center) }
            if !state.loading {
                Button("Refresh saved chat") { refresh() }.buttonStyle(ActionStyle(.secondary)).disabled(!canRefresh)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(24)
    }

    private var header: some View {
        HStack(spacing: 9) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text("Read-only reference").font(.caption.weight(.semibold))
                    Image(systemName: "lock.shield").font(.caption).foregroundStyle(Color.readableSecondary).accessibilityHidden(true)
                }
                if let snapshot = state.snapshot {
                    Text(verbatim: snapshot.scope.display).font(.caption).lineLimit(1).foregroundStyle(Color.readableSecondary)
                    Text("Saved \(snapshot.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2).foregroundStyle(Color.readableSecondary)
                    if let summary = model.sessions.first(where: { $0.id == snapshot.sessionID }),
                       summary.updatedAt > snapshot.updatedAt {
                        Text("Newer saved messages available").font(.caption2).foregroundStyle(Color.warmAccent)
                    }
                } else {
                    Text("Saved messages only · no model requests").font(.caption).foregroundStyle(Color.readableSecondary)
                }
            }
            Spacer(minLength: 7)
            Button { beginFind() } label: { Image(systemName: "magnifyingglass").frame(width: 28, height: 28) }
                .buttonStyle(WorkspaceButtonStyle()).help("Find in reference (⌘F)").accessibilityLabel("Find in reference")
                .keyboardShortcut("f", modifiers: .command).disabled(!canFind)
            Button { refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                .buttonStyle(ActionStyle(.secondary, compact: true))
                .disabled(!canRefresh || state.loading).help("Read the latest saved chat from disk")
        }.padding(13)
    }

    private var findBar: some View {
        HStack(spacing: 6) {
            TextField("Find in reference", text: $query).workspaceField().focused($findFocused)
                .onAppear { findFocused = true }.onSubmit { step(forward: true) }.onExitCommand { closeFind() }
            if findBusy || appliedFind != findRequest { ProgressView().controlSize(.small) }
            else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(selection.results.isEmpty ? "No matches" : "\(selection.position + 1) of \(selection.results.count)")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize()
            }
            Button { step(forward: false) } label: { Image(systemName: "chevron.up") }
                .buttonStyle(WorkspaceButtonStyle()).disabled(!canNavigate).accessibilityLabel("Previous matching message")
                .keyboardShortcut("g", modifiers: [.shift, .command])
            Button { step(forward: true) } label: { Image(systemName: "chevron.down") }
                .buttonStyle(WorkspaceButtonStyle()).disabled(!canNavigate).accessibilityLabel("Next matching message")
                .keyboardShortcut("g", modifiers: .command)
            Button("Done") { closeFind() }.buttonStyle(ActionStyle(.secondary, compact: true))
        }.padding(9)
    }

    private func transcript(_ snapshot: ReferenceChatSnapshot) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(snapshot.messages) { message in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: message.role == .user ? "person.crop.circle" : "bubble.left.and.bubble.right")
                                    .foregroundStyle(Color.readableSecondary).accessibilityHidden(true)
                                Text(message.role == .user ? "You" : "Chipmunk").font(.caption.weight(.semibold))
                                if message.state != .complete {
                                    Text(message.state.rawValue.capitalized).font(.caption2).foregroundStyle(.orange)
                                }
                                Spacer(minLength: 0)
                                MessageCopyButton(content: message.content, role: message.role)
                            }
                            if message.role == .assistant { MarkdownView(content: message.content).textSelection(.enabled) }
                            else { Text(verbatim: message.content).font(.system(size: reading.pointSize)).lineSpacing(reading.lineSpacing).textSelection(.enabled) }
                        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                            .background(selection.selected?.id == message.id && canNavigate ? Color.warmAccent.opacity(0.11)
                                        : message.role == .user ? Color.primary.opacity(0.035) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 10))
                            .id(message.id)
                    }
                    if snapshot.messages.isEmpty {
                        Text("This saved chat has no sent messages. Unsent drafts are not included.")
                            .font(.callout).foregroundStyle(Color.readableSecondary).padding(.top, 24)
                    }
                }.padding(14).frame(maxWidth: 700).frame(maxWidth: .infinity)
            }.onChange(of: selection.navigationRevision) { _ in
                if canNavigate, let id = selection.selected?.id { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private func refresh() {
        guard canRefresh, !state.loading else { return }
        closeFind()
        Task { await state.refresh { try await model.referenceChatSnapshot(id: state.sessionID) } }
    }
    private func invalidate(_ reason: ReferenceChatIssue) {
        closeFind()
        state.invalidate(reason.localizedDescription)
    }
    private func beginFind() {
        guard canFind else { return }
        findOpen = true
        findFocused = true
    }
    private func closeFind() {
        findOpen = false
        findFocused = false
        query = ""
        appliedFind = nil
        findBusy = false
        selection.replace(with: [])
    }
    private func step(forward: Bool) {
        guard canNavigate else { return }
        selection.move(forward: forward)
    }

    @MainActor private func search(_ request: ReferenceFindRequest?) async {
        guard let request, request == findRequest, let snapshot = state.snapshot else { return }
        guard !request.term.isEmpty else {
            selection.replace(with: [])
            appliedFind = request
            findBusy = false
            return
        }
        findBusy = true
        do {
            try await Task.sleep(nanoseconds: 140_000_000)
            let results = try await TranscriptSearch.load(snapshot.messages, term: request.term)
            guard request == findRequest, !Task.isCancelled else { return }
            selection.replace(with: results)
            appliedFind = request
            findBusy = false
        } catch { }
    }
}
