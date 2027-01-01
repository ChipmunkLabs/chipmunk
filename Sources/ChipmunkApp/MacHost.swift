import Combine
import CryptoKit
import Foundation
import Network
import ChipmunkCore

@MainActor
final class MacHost: ObservableObject {
    enum Target: Hashable {
        case chat(String)
        case artifact(UUID)
    }

    struct Device: Identifiable {
        let id: UUID
        let name: String
        fileprivate let key: SymmetricKey
    }

    struct Review {
        let request: UUID
        let device: UUID
        let offer: MacWire.EditOffer
    }

    @Published private(set) var review: Review?
    @Published private(set) var decidingReview: Review?
    private var outcomes = [UUID: MacWire.EditOutcome]()
    @Published private(set) var target: Target?
    @Published private(set) var title = ""
    @Published private(set) var port: UInt16?
    @Published private(set) var code: String?
    @Published private(set) var devices: [Device] = []
    @Published private(set) var issue: String?
    private(set) var writable = false
    private(set) var allowPause = false
    private(set) var name = ""
    private var modelID = ""
    private weak var owner: ChatViewModel?
    private var listener: NWListener?
    private var invitation: (key: SymmetricKey, expiry: ContinuousClock.Instant)?
    private var expiration: Task<Void, Never>?
    private var active: [ObjectIdentifier: NWConnection] = [:]
    private var faults: [ContinuousClock.Instant] = []

    func start(_ model: ChatViewModel, sharing selection: Target, name: String, writable: Bool, allowPause: Bool = false) {
        guard target == nil, !model.resetting else { return }
        issue = nil
        do {
            switch selection {
            case .chat(let id):
                guard let chat = model.current, chat.id == id, !writable || model.canUseEndpoint else {
                    throw MacWire.Issue.unavailable
                }
                title = chat.title
                modelID = model.selectedModel
            case .artifact(let id):
                model.artifacts.flush()
                guard !model.artifacts.unsaved, let item = model.artifacts.items.first(where: { $0.id == id }) else {
                    throw MacWire.Issue.unavailable
                }
                title = item.displayTitle
                modelID = ""
            }
            let params = MacWire.parameters()
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
            let server = try NWListener(using: params)
            self.owner = model
            self.target = selection
            self.writable = writable
            self.allowPause = allowPause
            self.name = Self.cleanName(name)
            listener = server
            server.stateUpdateHandler = { [weak self, weak server] state in
                Task { @MainActor in
                    guard let self, let server, self.listener === server else { return }
                    switch state {
                    case .ready:
                        self.port = server.port?.rawValue
                        self.invite()
                    case .failed, .waiting:
                        self.stop()
                        self.issue = "Couldn’t listen on IPv4 loopback. Try sharing again."
                    default: break
                    }
                }
            }
            server.newConnectionHandler = { [weak self, weak server] connection in
                Task { @MainActor in
                    guard let self, let server, self.listener === server else { connection.cancel(); return }
                    await self.serve(connection)
                }
            }
            server.start(queue: .main)
        } catch {
            stop()
            issue = (error as? MacWire.Issue)?.localizedDescription ?? "Couldn’t set up local sharing."
        }
    }

    private static func cleanName(_ input: String) -> String {
        let label = input.filter { $0.isLetter || $0.isNumber || " -_.".contains($0) }
            .trimmingCharacters(in: .whitespaces)
        return label.isEmpty ? "Mac" : String(label.prefix(40))
    }

    func invite() {
        guard port != nil, devices.count < 4 else { return }
        cancelInvitation()
        let key = SymmetricKey(size: .bits128)
        invitation = (key, .now.advanced(by: .seconds(300)))
        code = MacWire.code(key)
        expiration = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 300_000_000_000) } catch { return }
            self?.cancelInvitation()
        }
    }

    func cancelInvitation() {
        expiration?.cancel()
        expiration = nil
        invitation = nil
        code = nil
    }

    func revoke(_ id: UUID) {
        if review?.device == id { review = nil }
        if decidingReview?.device == id { decidingReview = nil }
        outcomes[id] = nil
        devices.removeAll { $0.id == id }
        owner?.stopLinkedGeneration(from: id)
    }

    func chatChanged() {
        if case .chat = target { stop() }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        active.values.forEach { $0.cancel() }
        active.removeAll()
        cancelInvitation()
        for device in devices { owner?.stopLinkedGeneration(from: device.id) }
        devices = []
        review = nil
        decidingReview = nil
        outcomes = [:]
        faults = []
        owner = nil
        port = nil
        target = nil
        title = ""
    }

    /// An offer is created only by a separate host click in the local diff.
    /// The recipient can answer its opaque ID once and cannot supply content.
    func shareEdit(_ request: UUID, with device: UUID, at now: Date = Date()) throws {
        reconcileReview(at: now)
        guard review == nil, decidingReview == nil, writable, let model = owner, !model.resetting, !model.projectActions.busy,
              case .chat(let chatID) = target, devices.contains(where: { $0.id == device }),
              let item = model.projectActions.pending, item.id == request, item.session == chatID,
              model.current?.id == chatID, item.root == model.coding.root,
              now < item.expires, case .edit(let edit) = item.action else { throw MacWire.Issue.denied }
        let offer = MacWire.EditOffer(id: UUID(), project: item.root.url.lastPathComponent,
                                      filename: edit.file.id, patch: edit.patch.text, expires: item.expires)
        guard try JSONEncoder().encode(offer).count <= 512 * 1024 else { throw MacWire.Issue.large }
        try model.projectActions.recordSharing(item.id)
        outcomes[device] = nil
        review = Review(request: request, device: device, offer: offer)
    }

    func withdrawEdit(_ id: UUID) {
        if let active = review, active.offer.id == id {
            outcomes[active.device] = .init(id: id, status: .closed)
            review = nil
        } else if let active = decidingReview, active.offer.id == id {
            outcomes[active.device] = .init(id: id, status: .closed)
            decidingReview = nil
        }
    }

    private func reconcileReview(at now: Date = Date()) {
        guard let active = review else { return }
        if active.offer.expires <= now {
            outcomes[active.device] = .init(id: active.offer.id, status: .expired)
            review = nil
            if owner?.projectActions.pending?.id == active.request { owner?.projectActions.discard(expired: true) }
        } else if owner?.projectActions.pending?.id != active.request {
            withdrawEdit(active.offer.id)
        }
    }

    private func decide(_ id: UUID, approved: Bool, device: UUID, model: ChatViewModel) async throws {
        reconcileReview()
        if outcomes[device]?.id == id { return }
        if decidingReview?.offer.id == id && decidingReview?.device == device { throw MacWire.Issue.busy }
        guard decidingReview == nil, let active = review, active.device == device, active.offer.id == id, writable,
              owner === model, devices.contains(where: { $0.id == device }),
              case .chat(let chatID) = target, model.current?.id == chatID,
              let item = model.projectActions.pending, item.id == active.request, item.session == chatID,
              item.root == model.coding.root, case .edit = item.action else { throw MacWire.Issue.stale }
        // Logically consume before an async read-only eligibility check. The
        // owner can still withdraw this exact pending decision; a revoked
        // device or replaced host cannot regain it through a late callback.
        review = nil
        decidingReview = active
        defer { if decidingReview?.offer.id == id { decidingReview = nil } }
        func deviceAndHostStillAuthorized() -> Bool {
            owner === model && writable && target == .chat(chatID) && devices.contains(where: { $0.id == device }) &&
            model.current?.id == chatID && !model.resetting
        }
        func exactDecisionStillAuthorized() -> Bool {
            deviceAndHostStillAuthorized() && decidingReview?.offer.id == id && decidingReview?.request == item.id &&
            decidingReview?.device == device && model.coding.root == item.root
        }
        var expiredBeforeDispatch = false
        func beforeDispatchAuthorized() -> Bool {
            if active.offer.expires <= Date() { expiredBeforeDispatch = true; return false }
            return exactDecisionStillAuthorized() && !Task.isCancelled && model.projectActions.pending?.id == item.id
        }
        let status: MacWire.EditOutcome.Status
        if approved {
            let applied = await model.projectActions.approve(item.id, model: model, paired: true,
                                                              stillAuthorized: beforeDispatchAuthorized)
            // The action itself may have legitimately consumed pending/expiry
            // after the final synchronous eligibility gate. Do not recheck
            // those here, but never reply with a snapshot to a revoked peer.
            guard deviceAndHostStillAuthorized() else { throw MacWire.Issue.denied }
            if let existing = outcomes[device], existing.id == id, existing.status == .closed {
                // Owner withdrawal closes only this review, not the pairing.
                // If an edit already committed before withdrawal, report its
                // real applied result rather than falsely promising undo.
                if applied { outcomes[device] = .init(id: id, status: .applied) }
                return
            }
            if !applied && !exactDecisionStillAuthorized() {
                guard decidingReview?.offer.id == id else { throw MacWire.Issue.stale }
                status = .closed
            } else { status = applied ? .applied : (expiredBeforeDispatch ? .expired : .inspect) }
        } else {
            guard beforeDispatchAuthorized() else { throw MacWire.Issue.stale }
            model.projectActions.discard(paired: true)
            status = .declined
        }
        outcomes[device] = .init(id: id, status: status)
    }

    private func serve(_ connection: NWConnection) async {
        faults.removeAll { $0.duration(to: .now) > .seconds(30) }
        guard faults.count < 24, active.count < 8,
              case let .hostPort(.ipv4(address), _) = connection.endpoint,
              address.rawValue == IPv4Address.loopback.rawValue else { connection.cancel(); return }
        let id = ObjectIdentifier(connection)
        active[id] = connection
        defer {
            connection.cancel()
            active[id] = nil
        }
        connection.start(queue: .global(qos: .userInitiated))
        MacWire.expire(connection)
        do {
            let data = try await MacWire.readFrame(connection, limit: MacWire.requestLimit)
            guard active[id] != nil else { return }
            let response = try await handle(MacWire.Packet(data))
            guard active[id] != nil else { return }
            try await MacWire.writeFrame(response, to: connection, limit: MacWire.limit)
        } catch {
            guard active[id] != nil else { return }
            faults.append(.now)
            try? await MacWire.writeFrame(Data(), to: connection, limit: MacWire.limit)
        }
    }

    private func handle(_ packet: MacWire.Packet) async throws -> Data {
        guard let model = owner, !model.resetting, let target else { throw MacWire.Issue.denied }
        let pairing = packet.recipient == "invite"
        let key: SymmetricKey
        if pairing {
            guard let invitation, invitation.expiry > .now, devices.count < 4 else { throw MacWire.Issue.denied }
            key = invitation.key
        } else {
            guard let device = devices.first(where: { $0.id.uuidString == packet.recipient }) else {
                throw MacWire.Issue.denied
            }
            key = device.key
        }
        let request = try packet.open(MacWire.Request.self, key: key, reply: false)
        guard (request.action == .pair) == pairing, request.cursor >= 0 else { throw MacWire.Issue.invalid }
        var response = MacWire.Reply(id: request.id)
        let deviceID = pairing ? request.id : UUID(uuidString: packet.recipient)!
        do {
            switch request.action {
            case .pair:
                guard !devices.contains(where: { $0.id == deviceID }) else { throw MacWire.Issue.denied }
                let secret = SymmetricKey(size: .bits256)
                let device = Device(id: deviceID, name: Self.cleanName(request.name ?? ""), key: secret)
                response.snapshot = try snapshot(model, target, cursor: 0)
                response.sessionKey = secret.withUnsafeBytes { Data($0) }
                devices.append(device)
                cancelInvitation()
            case .leave: revoke(deviceID)
            case .read: response.snapshot = try snapshot(model, target, cursor: request.cursor)
            case .decide:
                guard let id = request.change, let approved = request.approve, request.text == nil,
                      request.expected == nil, request.plugin == nil else { throw MacWire.Issue.invalid }
                _ = try snapshot(model, target, cursor: request.cursor) // validate before any side effect
                try await decide(id, approved: approved, device: deviceID, model: model)
                guard owner === model, self.target == target, devices.contains(where: { $0.id == deviceID }) else {
                    throw MacWire.Issue.denied
                }
                response.snapshot = try snapshot(model, target, cursor: request.cursor)
                response.acknowledged = id
            case .pause:
                guard allowPause, let plugin = request.plugin else { throw MacWire.Issue.denied }
                model.plugins.setPaused(true, for: plugin)
                response.snapshot = try snapshot(model, target, cursor: request.cursor)
            case .write:
                guard writable, let change = request.change, let text = request.text,
                      let expected = request.expected else { throw MacWire.Issue.denied }
                try await apply(text, change: change, expected: expected, to: target, model: model, device: deviceID)
                guard devices.contains(where: { $0.id == deviceID }), self.target == target else {
                    throw MacWire.Issue.denied
                }
                response.acknowledged = change
                response.snapshot = try snapshot(model, target, cursor: request.cursor)
            }
        } catch {
            response.error = (error as? MacWire.Issue) ?? .unavailable
        }
        if !pairing && response.error == nil {
            reconcileReview()
            if let review, review.device == deviceID { response.snapshot?.edit = review.offer }
            response.snapshot?.outcome = outcomes[deviceID]
        }
        let result = try MacWire.Packet.seal(response, recipient: packet.recipient, key: key, reply: true)
        if result.count <= MacWire.limit { return result }
        if pairing { revoke(deviceID) }
        return try MacWire.Packet.seal(MacWire.Reply(id: request.id, error: .large),
                                       recipient: packet.recipient, key: key, reply: true)
    }

    private func snapshot(_ model: ChatViewModel, _ target: Target, cursor: Int) throws -> MacWire.Snapshot {
        var view: MacWire.Snapshot
        switch target {
        case .chat(let id):
            guard let chat = model.current, chat.id == id else { throw MacWire.Issue.unavailable }
            guard cursor < chat.nextEvent else { throw MacWire.Issue.stale }
            view = .init(kind: .chat, title: chat.title, host: name, model: modelID,
                         writable: writable, revision: chat.nextEvent)
            view.canWrite = model.canUseEndpoint && !model.isGenerating && model.selectedModel == modelID
            var size = 0
            // A cursor is a persisted message position, never an array offset.
            // Newer turns are fetched in order even after a long disconnect.
            for message in chat.messages where message.position > cursor {
                if !view.messages.isEmpty && (view.messages.count >= 64 || size + message.content.utf8.count > 320 * 1024) {
                    view.more = true
                    break
                }
                guard message.content.utf8.count <= 768 * 1024 else { throw MacWire.Issue.large }
                size += message.content.utf8.count
                view.messages.append(message)
            }
            if !view.more && model.isStreaming && !model.draftReply.isEmpty {
                view.streaming = String(model.draftReply.suffix(8192))
            }
        case .artifact(let id):
            guard let item = model.artifacts.items.first(where: { $0.id == id }) else { throw MacWire.Issue.unavailable }
            view = .init(kind: .artifact, title: item.displayTitle, host: name, model: "",
                         writable: writable, revision: item.revisionNumber)
            view.canWrite = !model.artifacts.unsaved && model.artifacts.revising == nil && model.artifacts.proposal == nil
            if view.revision != cursor { view.document = item.body }
        }
        if allowPause { view.plugins = WorkspacePlugin.allCases.filter { model.plugins.enabled.contains($0) } }
        return view
    }

    private func apply(_ text: String, change: UUID, expected: Int, to target: Target, model: ChatViewModel,
                       device: UUID) async throws {
        switch target {
        case .chat(let id):
            guard let session = model.current, session.id == id else { throw MacWire.Issue.unavailable }
            if let old = session.messages.first(where: { $0.id == change }) {
                guard old.role == .user, old.content == text else { throw MacWire.Issue.stale }
                return
            }
            guard expected == session.nextEvent else { throw MacWire.Issue.stale }
            guard model.selectedModel == modelID else { throw MacWire.Issue.unavailable }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  text.utf8.count <= MacWire.promptLimit else { throw MacWire.Issue.large }
            try await model.acceptLinkedPrompt(text, change: change, session: session, device: device, model: modelID)
        case .artifact(let id):
            guard let item = model.artifacts.items.first(where: { $0.id == id }) else { throw MacWire.Issue.unavailable }
            if let old = item.revisions.first(where: { $0.id == change }) {
                guard old.body == text else { throw MacWire.Issue.stale }
                return
            }
            guard item.revisionNumber == expected else { throw MacWire.Issue.stale }
            try model.artifacts.acceptLinkedEdit(item, body: text, change: change)
        }
    }
}
