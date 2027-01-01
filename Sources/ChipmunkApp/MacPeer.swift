import Combine
import CryptoKit
import Foundation
import ChipmunkCore

@MainActor
final class MacPeer: ObservableObject {
    struct Session {
        let port: UInt16
        let device: UUID
        let key: SymmetricKey

        func send(_ request: MacWire.Request) async throws -> MacWire.Reply {
            let response = try await MacWire.exchange(request, port: port, recipient: device.uuidString, key: key)
            if let issue = response.error { throw issue }
            return response
        }
    }

    @Published private(set) var view: MacWire.Snapshot?
    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var issue: MacWire.Issue?
    @Published private(set) var working = false
    @Published private(set) var online = false
    @Published private(set) var waiting = false
    @Published private(set) var document = ""
    @Published private(set) var conflict = false
    @Published var draft = ""
    private(set) var receivedAt: Date?
    private var session: Session?
    private var epoch = UUID()
    private var pending: MacWire.Request?
    private var cursor = 0
    var connected: Bool { session != nil }
    var editing: Bool { view?.kind == .artifact && document != draft }
    var ready: Bool {
        guard let view, view.writable, online, !working, !conflict, view.canWrite, !view.more else { return false }
        if waiting { return true }
        return view.kind == .artifact ? editing && draft.utf8.count <= ArtifactLibrary.sizeLimit :
            !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft.utf8.count <= MacWire.promptLimit
    }

    func connect(code: String, port: UInt16, name: String) async {
        guard !working, session == nil else { return }
        let token = epoch
        working = true
        defer { if epoch == token { working = false } }
        do {
            let request = MacWire.Request(action: .pair, name: String(name.prefix(40)))
            let reply = try await MacWire.exchange(request, port: port, recipient: "invite", key: MacWire.key(code))
            guard token == epoch else { return }
            if let error = reply.error { throw error }
            guard let secret = reply.sessionKey, secret.count == 32, let snapshot = reply.snapshot else {
                throw MacWire.Issue.invalid
            }
            let new = Session(port: port, device: request.id, key: SymmetricKey(data: secret))
            try receive(snapshot)
            session = new
            issue = nil
            online = true
        } catch { if token == epoch { failed(error) } }
    }

    func refresh() async { await perform(MacWire.Request(action: .read, cursor: cursor)) }

    func respond(to offer: MacWire.EditOffer, approve: Bool) async {
        guard online, !working, view?.kind == .chat, view?.writable == true,
              view?.edit == offer, offer.expires > Date() else { return }
        await perform(MacWire.Request(action: .decide, cursor: cursor, change: offer.id, approve: approve))
    }

    func pause(_ plugin: WorkspacePlugin) async {
        guard view?.plugins?.contains(plugin) == true else { return }
        await perform(MacWire.Request(action: .pause, cursor: cursor, plugin: plugin))
    }

    func submit() async {
        guard ready, let view else { return }
        let text = view.kind == .chat ? draft.trimmingCharacters(in: .whitespacesAndNewlines) : draft
        var request = pending ?? MacWire.Request(action: .write, cursor: cursor, expected: view.revision,
                                                 change: UUID(), text: text)
        request.cursor = cursor
        pending = request
        waiting = true
        await perform(request)
    }

    func discardDraft() {
        draft = view?.kind == .artifact ? document : ""
        pending = nil
        waiting = false
        conflict = false
        issue = nil
    }

    private func perform(_ request: MacWire.Request) async {
        guard let session, !working else { return }
        let token = epoch
        working = true
        defer { if token == epoch { working = false } }
        do {
            let response = try await session.send(request)
            guard token == epoch else { return }
            guard let snapshot = response.snapshot, snapshot.kind == view?.kind else { throw MacWire.Issue.invalid }
            if request.action == .write {
                guard response.acknowledged == pending?.change else { throw MacWire.Issue.invalid }
                pending = nil
                waiting = false
                if view?.kind == .chat { draft = "" } else { draft = document }
            }
            if request.action == .decide {
                guard response.acknowledged == request.change, snapshot.outcome?.id == request.change else {
                    throw MacWire.Issue.invalid
                }
            }
            try receive(snapshot)
            if issue != .stale || !conflict && !waiting { issue = nil }
            online = true
        } catch {
            guard token == epoch else { return }
            if let problem = error as? MacWire.Issue, problem != .offline && problem != .invalid, request.action == .write {
                pending = nil
                waiting = false
            }
            failed(error)
        }
    }

    private func receive(_ snapshot: MacWire.Snapshot) throws {
        if let edit = snapshot.edit {
            guard snapshot.kind == .chat, snapshot.writable, !edit.filename.isEmpty,
                  edit.patch.utf8.count <= 512 * 1024, edit.expires.timeIntervalSince1970.isFinite,
                  ProjectFolderScope.permitted(edit.filename) else { throw MacWire.Issue.invalid }
        }
        if snapshot.kind == .chat {
            var last = cursor
            for message in snapshot.messages {
                guard message.position > last, message.position < snapshot.revision else { throw MacWire.Issue.invalid }
                last = message.position
            }
            if !snapshot.messages.isEmpty {
                messages.append(contentsOf: snapshot.messages)
                cursor = last
            }
            if let id = pending?.change, messages.contains(where: { $0.id == id && $0.role == .user }) {
                discardDraft()
            }
        } else if let latest = snapshot.document {
            let changed = editing
            document = latest
            if !changed || draft == latest {
                draft = latest
                conflict = false
                pending = nil
                waiting = false
            } else {
                conflict = true
                pending = nil
                waiting = false
            }
            cursor = snapshot.revision
        }
        receivedAt = Date()
        view = snapshot
    }

    private func failed(_ error: Error) {
        let problem = (error as? MacWire.Issue) ?? .offline
        switch problem {
        case .denied, .unavailable: disconnect(notify: false)
        case .offline, .invalid: online = false
        default: break
        }
        issue = problem
    }

    func disconnect(notify: Bool = true) {
        let old = session
        epoch = UUID()
        view = nil
        receivedAt = nil
        session = nil
        messages = []
        document = ""
        draft = ""
        pending = nil
        cursor = 0
        online = false
        working = false
        conflict = false
        waiting = false
        issue = nil
        if notify, let old { Task { _ = try? await old.send(.init(action: .leave)) } }
    }
}
