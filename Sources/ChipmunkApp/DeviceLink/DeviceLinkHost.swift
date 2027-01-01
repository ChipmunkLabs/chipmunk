#if os(macOS)
import Combine
import CryptoKit
import Foundation
import Network

@MainActor
final class DeviceLinkHost: ObservableObject {
    private typealias Wire = DeviceLinkWire

    struct Pending: Identifiable {
        let id = UUID()
        let name: String
        let verification: String
        let expires: Date
    }

    private struct Grant: Codable {
        var peer: DeviceLinkPeer
        let publicKey: Data
    }

    private struct Record: Codable {
        let identity: Data
        let name: String
        let port: UInt16
        var grants: [Grant]
    }

    private struct Invitation {
        let key: Data
        let expires: Date
        let deadline: ContinuousClock.Instant
    }

    @Published private(set) var hosting = false
    @Published private(set) var port: UInt16?
    @Published private(set) var fingerprint: String?
    @Published private(set) var name = ""
    @Published private(set) var remembered = false
    @Published private(set) var devices: [DeviceLinkPeer] = []
    @Published private(set) var issue: String?
    @Published private(set) var code: String?
    /// Local display only. The one-time encrypted enrollment still checks its monotonic deadline.
    var invitationExpires: Date? { invitation?.expires }
    @Published private(set) var pending: Pending?

    var handler: (@MainActor (Data, DeviceLinkPeer) async throws -> Data)?
    var onRevoke: (@MainActor (UUID) -> Void)?

    private let store: DeviceLinkStore
    private let slot: DeviceLinkStore.Slot
    private let now: () -> Date
    private var identity: Wire.Identity?
    private var listener: NWListener?
    // Network admission must not depend on AppKit's current main run-loop
    // mode. Published authorization state remains exclusively MainActor.
    private let listenerQueue = DispatchQueue(label: "Chipmunk.DeviceLink.Listener", qos: .userInitiated)
    private(set) var acceptedConnectionCount = 0
    /// Local diagnostic labels only, never peer identifiers, verification
    /// values, keys, addresses, names or handshake bytes.
    private(set) var handshakeStage = "none"
    private(set) var handshakeFailure: String?
    private var bindRetry: Task<Void, Never>?
    private var grants: [Grant] = [] {
        didSet { devices = grants.map(\.peer) }
    }
    private var invitation: Invitation?
    private var decision: CheckedContinuation<DeviceLinkAccess?, Never>?
    private var decisionConnection: ObjectIdentifier?
    private var decisionDeadline: ContinuousClock.Instant?
    private var expiry: Task<Void, Never>?
    private var active: [ObjectIdentifier: DeviceLinkConnection] = [:]
    private var requests: [ObjectIdentifier: UUID] = [:]
    private var work: [ObjectIdentifier: Task<Data, Error>] = [:]
    private var faults: [ContinuousClock.Instant] = []

    init(store: DeviceLinkStore = .keychain, libraryID: String = "default", now: @escaping () -> Date = Date.init) {
        self.store = store
        self.now = now
        self.slot = .host(Data(SHA256.hash(data: Data(libraryID.utf8))).base64EncodedString())
    }

    func start(name: String, port: UInt16 = DeviceLinkWire.defaultPort, remember: Bool = false) {
        guard !hosting else { return }
        do {
            let label = try Wire.label(name)
            if remember, try store.load(Record.self, from: slot) != nil {
                issue = "Resume saved devices or forget them before creating a new saved host."
                return
            }
            try listen(identity: .init(), name: label, port: port, grants: [], remember: remember)
        } catch { issue = error.localizedDescription }
    }

    @discardableResult
    func restore() throws -> Bool {
        guard !hosting else { throw DeviceLinkError.busy }
        guard var record = try store.load(Record.self, from: slot) else { return false }
        guard let key = try? Wire.Identity(rawRepresentation: record.identity), record.port != 0,
              record.grants.count <= 8, record.grants.allSatisfy({ $0.publicKey.count == 32 && $0.peer.hostGrantValid })
        else { throw DeviceLinkError.storage }
        record.grants.removeAll { $0.peer.expires <= now() }
        for index in record.grants.indices { record.grants[index].peer.generation = UUID() }
        try listen(identity: key, name: record.name, port: record.port, grants: record.grants, remember: true)
        return true
    }

    private func listen(identity: Wire.Identity, name: String, port: UInt16, grants: [Grant], remember: Bool, retries: Int = 5) throws {
        let parameters = Wire.parameters(loopback: true)
        guard let endpoint = NWEndpoint.Port(rawValue: port) else { throw DeviceLinkError.invalid }
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: endpoint)
        let server = try NWListener(using: parameters)
        self.identity = identity
        self.name = name
        self.grants = grants
        remembered = remember
        issue = nil
        listener = server
        acceptedConnectionCount = 0
        handshakeStage = "listening"; handshakeFailure = nil
        hosting = true
        fingerprint = Wire.fingerprint(identity.publicKey.rawRepresentation)
        server.stateUpdateHandler = { [weak self, weak server] state in
            Task { @MainActor in
                guard let self, let server, self.listener === server else { return }
                switch state {
                case .ready:
                    self.bindRetry?.cancel()
                    self.bindRetry = nil
                    self.port = server.port?.rawValue
                    self.scheduleExpiry()
                case .failed(let error), .waiting(let error):
                    // Network.framework releases a canceled listener asynchronously.
                    // Retry the *same* explicit loopback port briefly on immediate
                    // Stop → Resume. Never choose another port or share a binding.
                    if case .posix(.EADDRINUSE) = error, retries > 0, self.port == nil {
                        guard self.bindRetry == nil else { return }
                        self.bindRetry = Task { @MainActor [weak self, weak server] in
                            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                            guard let self, let server, self.listener === server, self.port == nil else { return }
                            self.bindRetry = nil
                            server.cancel()
                            do { try self.listen(identity: identity, name: name, port: port, grants: grants, remember: remember, retries: retries - 1) }
                            catch { self.stop(); self.issue = "Can’t listen on 127.0.0.1. Check that the port is available." }
                        }
                    } else {
                        self.stop()
                        self.issue = "Can’t listen on 127.0.0.1. Check that the port is available."
                    }
                default: break
                }
            }
        }
        server.newConnectionHandler = { [weak self, weak server] connection in
            Task { @MainActor in
                guard let self, let server, self.listener === server else { connection.cancel(); return }
                self.acceptedConnectionCount += 1
                await self.serve(connection)
            }
        }
        server.start(queue: listenerQueue)
    }

    func stop() {
        bindRetry?.cancel()
        bindRetry = nil
        listener?.cancel()
        listener = nil
        expiry?.cancel()
        expiry = nil
        finishDecision(nil)
        cancelInvitation()
        active.values.forEach { $0.cancel() }
        work.values.forEach { $0.cancel() }
        active.removeAll()
        requests.removeAll()
        work.removeAll()
        faults.removeAll()
        let previous = devices
        grants = []
        identity = nil
        port = nil
        name = ""
        fingerprint = nil
        remembered = false
        hosting = false
        previous.forEach { onRevoke?($0.id) }
    }

    /// Explicitly remove this library's host record even if currently stopped.
    func forgetAll() {
        stop()
        do {
            try store.remove(slot)
            issue = nil
        } catch { issue = error.localizedDescription }
    }

    private func save(_ grants: [Grant]) throws {
        guard remembered else { return }
        guard let identity, let port else { throw DeviceLinkError.unavailable }
        try store.save(Record(identity: identity.rawRepresentation, name: name, port: port, grants: grants), to: slot)
    }

    func invite() {
        guard port != nil, pending == nil, grants.count < 8 else { return }
        let key = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        invitation = Invitation(key: key, expires: now().addingTimeInterval(300), deadline: .now.advanced(by: .seconds(300)))
        code = Wire.format(key)
    }

    func cancelInvitation() {
        invitation = nil
        code = nil
    }

    func approve(_ id: UUID, access: DeviceLinkAccess) {
        guard let pending, pending.id == id else { return }
        finishDecision(pending.expires > now() && (decisionDeadline.map { $0 > .now } ?? false) ? access : nil)
    }

    func decline(_ id: UUID) {
        if pending?.id == id { finishDecision(nil) }
    }

    private func finishDecision(_ access: DeviceLinkAccess?) {
        let continuation = decision
        decision = nil
        decisionConnection = nil; decisionDeadline = nil
        pending = nil
        continuation?.resume(returning: access)
    }

    private func transportClosed(_ token: ObjectIdentifier) {
        // A lost enrollment connection must not keep the single owner
        // approval slot occupied until a framework callback arrives. A
        // durable authenticated operation is not cancelled solely by a
        // transport deadline; its exact ledger receipt remains recoverable.
        if decisionConnection == token { finishDecision(nil) }
    }

    func revoke(_ id: UUID) {
        revoke(id, except: nil)
    }

    private func revoke(_ id: UUID, except current: ObjectIdentifier?) {
        guard grants.contains(where: { $0.peer.id == id }) else { return }
        grants.removeAll { $0.peer.id == id }
        for (token, device) in requests where device == id && token != current {
            work[token]?.cancel()
            active[token]?.cancel()
        }
        onRevoke?(id)
        do { try save(grants) } catch {
            // Never leave a stale saved roster silently usable after revoke.
            stop()
            do {
                try store.remove(slot)
                issue = "Couldn’t update saved devices. All saved access was removed. Pair again."
            } catch {
                issue = "Hosting stopped. Unlock Keychain and forget saved devices before resuming."
            }
        }
    }

    func isAuthorized(_ peer: DeviceLinkPeer) -> Bool {
        guard port != nil, let current = devices.first(where: { $0.id == peer.id }) else { return false }
        return current.hostGrantValid && peer.hostGrantValid &&
            current.generation == peer.generation && current.access == peer.access && current.expires > now()
    }

    private func scheduleExpiry() {
        expiry?.cancel()
        expiry = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self else { return }
                if let invitation, invitation.expires <= now() || invitation.deadline <= .now { cancelInvitation() }
                if let pending, pending.expires <= now() || (decisionDeadline.map { $0 <= .now } ?? true) { finishDecision(nil) }
                for device in devices where device.expires <= now() { revoke(device.id) }
            }
        }
    }

    private func serve(_ raw: NWConnection) async {
        faults.removeAll { $0.duration(to: .now) > .seconds(30) }
        handshakeStage = "admission check"; handshakeFailure = nil
        guard active.count < 12, faults.count < 24, let identity else {
            handshakeStage = "admission capacity or stopped host"; raw.cancel(); return
        }
        guard case let .hostPort(.ipv4(ip), _) = raw.endpoint,
              ip.rawValue == IPv4Address.loopback.rawValue else {
            handshakeStage = "admission endpoint rejected"; raw.cancel(); return
        }
        let token = ObjectIdentifier(raw)
        handshakeStage = "connection start requested"
        let connection = DeviceLinkConnection(raw, role: .host, onClose: { [weak self] _ in
            Task { @MainActor in self?.transportClosed(token) }
        })
        active[token] = connection
        let timeout = Wire.timeout(connection)
        defer {
            timeout.cancel()
            connection.cancel()
            active[token] = nil
            requests[token] = nil
            work[token] = nil
        }
        do {
            let server = try JSONEncoder().encode(Wire.Hello(identity))
            handshakeStage = "server hello write pending"
            try await Wire.write(server, to: connection)
            handshakeStage = "client hello read pending"
            let client = try await Wire.read(from: connection)
            handshakeStage = "client hello read"
            let hello = try JSONDecoder().decode(Wire.ClientHello.self, from: client)
            guard active[token] != nil else { return }
            let channel = try Wire.Channel(local: identity, remote: hello.device, server: server, client: client,
                                           invitation: hello.pairing ? invitation?.key : nil)
            if hello.pairing {
                try await enroll(hello, channel: channel, connection: connection, timeout: timeout)
            } else {
                try await respond(hello, channel: channel, connection: connection)
            }
        } catch {
            guard active[token] != nil else { return }
            handshakeFailure = (error as? DeviceLinkError).map { String(describing: $0) } ?? "other handshake failure"
            faults.append(.now)
            // No detailed unauthenticated errors or application data.
            try? await Wire.write(Data(), to: connection)
        }
    }

    private func enroll(_ hello: Wire.ClientHello, channel: Wire.Channel, connection: DeviceLinkConnection,
                        timeout: DeviceLinkCallbackBridge.Deadline) async throws {
        let token = connection.token
        let expected = invitation
        handshakeStage = "encrypted name read pending"
        let bytes = try await channel.receive(.name, on: connection)
        handshakeStage = "encrypted name read"
        guard active[token] != nil, let expected, invitation?.key == expected.key,
              expected.expires > now(), expected.deadline > .now, pending == nil, grants.count < 8,
              let text = String(data: bytes, encoding: .utf8) else { throw DeviceLinkError.denied }
        let label = try Wire.label(text)
        cancelInvitation()
        timeout.cancel()
        let approvalTimeout = Wire.timeout(connection, seconds: 135)
        defer { approvalTimeout.cancel() }
        let request = Pending(name: label, verification: channel.verification, expires: now().addingTimeInterval(120))
        let monotonicApproval = ContinuousClock.now.advanced(by: .seconds(120))
        handshakeStage = "ready signal write pending"
        try await channel.send(step: .ready, on: connection)
        handshakeStage = "verification pending"
        guard active[token] != nil, connection.isOpen, pending == nil else { throw DeviceLinkError.denied }
        let access = await withCheckedContinuation { (continuation: CheckedContinuation<DeviceLinkAccess?, Never>) in
            guard connection.isOpen, monotonicApproval > .now else { continuation.resume(returning: nil); return }
            decision = continuation; decisionConnection = token; decisionDeadline = monotonicApproval
            pending = request
        }
        guard let access, active[token] != nil, connection.isOpen else {
            if connection.isOpen { try await channel.send(step: .decision, on: connection) }
            return
        }
        let peer = DeviceLinkPeer(id: UUID(), name: label, access: access,
                                  expires: now().addingTimeInterval(30 * 86_400), lastSeen: now())
        guard let clientPeer = peer.clientProjection() else { throw DeviceLinkError.invalid }
        let offer = try JSONEncoder().encode(Wire.Offer(name: name, peer: clientPeer))
        try await channel.send(offer, step: .decision, on: connection)
        // Don't retain a grant for a client that disconnected during approval.
        _ = try await channel.receive(.confirm, on: connection)
        guard active[token] != nil, connection.isOpen, request.expires > now(), monotonicApproval > .now, grants.count < 8 else { throw DeviceLinkError.denied }
        let next = grants + [Grant(peer: peer, publicKey: hello.device.identity)]
        do { try save(next) } catch {
            issue = error.localizedDescription
            try await channel.send(Data([1]), step: .paired, on: connection)
            return
        }
        grants = next
        try await channel.send(step: .paired, on: connection)
        handshakeStage = "paired"
    }

    private func respond(_ hello: Wire.ClientHello, channel: Wire.Channel, connection: DeviceLinkConnection) async throws {
        let token = connection.token
        let bytes = try await channel.receive(.request, on: connection)
        guard active[token] != nil, connection.isOpen, let raw = bytes.first, let command = Wire.Command(rawValue: raw)
        else { throw DeviceLinkError.invalid }
        var result = Data([0])
        do {
            guard let index = grants.firstIndex(where: { $0.peer.id == hello.id && $0.publicKey == hello.device.identity })
            else { throw DeviceLinkError.denied }
            guard grants[index].peer.expires > now() else { throw DeviceLinkError.expired }
            requests[token] = hello.id
            switch command {
            case .leave:
                revoke(hello.id, except: token)
            case .exchange:
                guard let handler else { throw DeviceLinkError.unavailable }
                grants[index].peer.lastSeen = now()
                let peer = grants[index].peer
                let task = Task {
                    guard self.isAuthorized(peer), connection.isOpen, !Task.isCancelled else { throw DeviceLinkError.denied }
                    return try await handler(Data(bytes.dropFirst()), peer)
                }
                work[token] = task
                let reply = try await task.value
                guard isAuthorized(peer) else { throw DeviceLinkError.denied }
                guard reply.count <= Wire.limit else { throw DeviceLinkError.large }
                result.append(reply)
            }
        } catch {
            result = Data([((error as? DeviceLinkError) ?? .unavailable).rawValue])
        }
        guard active[token] != nil else { return }
        try await channel.send(result, step: .reply, on: connection)
    }
}
#endif
