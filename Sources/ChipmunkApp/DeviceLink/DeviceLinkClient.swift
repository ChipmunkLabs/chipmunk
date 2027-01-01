import Combine
import CryptoKit
import Foundation
import Network

@MainActor
final class DeviceLinkClient: ObservableObject {
    private typealias Wire = DeviceLinkWire

    private struct Credential: Codable {
        let host: String
        let port: UInt16
        let identity: Data
        let localKey: Data
        let hostKey: Data
        let name: String
        var peer: DeviceLinkPeer
    }

    @Published private(set) var peer: DeviceLinkPeer?
    @Published private(set) var hostName: String?
    @Published private(set) var fingerprint: String?
    @Published private(set) var verification: String?
    @Published private(set) var pendingFingerprint: String?
    @Published private(set) var remembered = false
    private let store: DeviceLinkStore
    private let now: () -> Date
    private var credential: Credential?
    private var active: DeviceLinkConnection?
    /// Local redacted pairing progress, never a network message.
    private(set) var pairingStage = "none"

    init(store: DeviceLinkStore = .keychain, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.now = now
    }

    func pair(host: String, port: UInt16, code: String, name: String, remember: Bool) async throws {
        guard active == nil, credential == nil else { throw DeviceLinkError.busy }
        guard retiredPairing?.credentialRemoved != false else { throw DeviceLinkError.storage }
        retiredPairing = nil
        let invitation = try Wire.invitationKey(code)
        let label = try Wire.label(name)
        let id = UUID(), identity = Wire.Identity()
        pairingStage = "connection start requested"
        let connection = try connect(host, port)
        let timeout = Wire.timeout(connection, seconds: 150)
        defer { timeout.cancel(); finish(connection) }
        try await withTaskCancellationHandler {
            let (channel, hostKey) = try await handshake(connection, id: id, identity: identity, invitation: invitation)
            pairingStage = "encrypted name write pending"
            try await channel.send(Data(label.utf8), step: .name, on: connection)
            pairingStage = "ready signal read pending"
            do {
                _ = try await channel.receive(.ready, on: connection)
            } catch DeviceLinkError.invalid {
                // Only enrollment maps rejection of an unknown invitation to
                // denial. A paired client requires an authenticated revocation.
                throw DeviceLinkError.denied
            }
            try check(connection)
            pendingFingerprint = Wire.fingerprint(hostKey)
            pairingStage = "verification pending"
            verification = channel.verification
            let decision = try await channel.receive(.decision, on: connection)
            try check(connection)
            guard !decision.isEmpty else { throw DeviceLinkError.denied }
            let offer = try JSONDecoder().decode(Wire.Offer.self, from: decision)
            guard offer.peer.clientGrantValid, offer.peer.name == label, offer.peer.expires > now(),
                  try Wire.label(offer.name) == offer.name else { throw DeviceLinkError.invalid }
            try await channel.send(step: .confirm, on: connection)
            let result = try await channel.receive(.paired, on: connection)
            try check(connection)
            guard result.isEmpty else { throw DeviceLinkError.unavailable }
            let saved = Credential(host: host, port: port, identity: identity.rawRepresentation,
                                   localKey: Wire.randomKey(), hostKey: hostKey, name: offer.name, peer: offer.peer)
            if remember { try store.save(saved, to: .client) }
            install(saved, remember: remember)
            pairingStage = "paired"
        } onCancel: { connection.cancel(.cancelled) }
    }

    /// Bounded, exact local cleanup metadata only. It contains no host
    /// address, name, secret, source or action payload.
    struct RetiredPairing {
        let peerID: UUID
        let wasRemembered: Bool
        let credentialRemoved: Bool
    }
    private(set) var retiredPairing: RetiredPairing?

    private func validateStored(_ saved: Credential) throws {
        guard saved.peer.clientGrantValid, saved.hostKey.count == 32,
              saved.identity.count == 32, saved.localKey.count == 32,
              saved.port > 0, (try? Wire.address(saved.host)) != nil else { throw DeviceLinkError.storage }
    }

    /// Explicit disconnected forget reads exactly the one client slot. A
    /// corrupt or changed peer must not authorize arbitrary cache deletion.
    func savedPeerForCleanup() throws -> UUID? {
        guard credential == nil, active == nil else { throw DeviceLinkError.busy }
        guard let saved = try store.load(Credential.self, from: .client) else { return nil }
        try validateStored(saved)
        return saved.peer.id
    }

    func forgetSavedPeer(_ expected: UUID) throws {
        guard try savedPeerForCleanup() == expected else { throw DeviceLinkError.storage }
        try store.remove(.client)
        remembered = false
        if retiredPairing?.peerID == expected { retiredPairing = nil }
    }

    func confirmNoSavedPairing() throws {
        guard try savedPeerForCleanup() == nil else { throw DeviceLinkError.storage }
        remembered = false; retiredPairing = nil
    }

    /// The same exact current grant is checked on foreground and by a local
    /// expiry timer, without contacting the host or accepting new work.
    func expireIfNeeded() -> Bool {
        guard let saved = credential, saved.peer.expires <= now() else { return false }
        retire(saved, removeStored: remembered)
        return true
    }

    /// Access ending wins over cleanup failures. The original authenticated
    /// denial/expiry is always propagated and active credentials cleared.
    private func retire(_ saved: Credential, removeStored: Bool) {
        disconnect()
        var removed = !removeStored
        if removeStored {
            do {
                // Never remove another newly saved pairing on a shared slot.
                if let existing = try savedPeerForCleanup() {
                    guard existing == saved.peer.id else { throw DeviceLinkError.storage }
                    try store.remove(.client)
                }
                removed = true
                remembered = false
            } catch { remembered = true }
        }
        retiredPairing = .init(peerID: saved.peer.id, wasRemembered: removeStored, credentialRemoved: removed)
    }

    @discardableResult
    func restore() throws -> Bool {
        guard active == nil, credential == nil else { throw DeviceLinkError.busy }
        guard retiredPairing?.credentialRemoved != false else { throw DeviceLinkError.storage }
        retiredPairing = nil
        guard let saved = try store.load(Credential.self, from: .client) else { remembered = false; return false }
        try validateStored(saved)
        guard saved.peer.expires > now() else {
            retire(saved, removeStored: true)
            throw DeviceLinkError.expired
        }
        install(saved, remember: true)
        return true
    }

    private func install(_ saved: Credential, remember: Bool) {
        credential = saved
        retiredPairing = nil
        remembered = remember
        hostName = saved.name
        fingerprint = Wire.fingerprint(saved.hostKey)
        peer = saved.peer
    }

    func disconnect() {
        active?.cancel(.cancelled)
        active = nil
        credential = nil
        verification = nil
        pendingFingerprint = nil
        hostName = nil
        fingerprint = nil
        peer = nil
    }

    /// Called only after the pinned host returns an authenticated monitor
    /// catalog. Older phone versions may have saved the projected .read
    /// role while discarding the optional scope marker. Only narrow.
    func adoptAuthenticatedMonitorScope() throws {
        guard var saved = credential, saved.peer.access == .read else { throw DeviceLinkError.invalid }
        if saved.peer.scope == .codingMonitor { return }
        saved.peer.scope = .codingMonitor
        credential = saved
        peer?.scope = .codingMonitor
        if remembered { try store.save(saved, to: .client) }
    }

    func forget() throws {
        let expected = credential?.peer.id ?? retiredPairing?.peerID
        let removeStored = remembered
        disconnect()
        if removeStored {
            guard let expected else { throw DeviceLinkError.storage }
            do {
                if let current = try savedPeerForCleanup() {
                    guard current == expected else { throw DeviceLinkError.storage }
                    try forgetSavedPeer(expected)
                } else { remembered = false }
            } catch {
                retiredPairing = .init(peerID: expected, wasRemembered: true, credentialRemoved: false)
                remembered = true
                throw error
            }
        }
        // A temporary current link never removes an older saved peer's slot.
        remembered = false
        retiredPairing = nil
    }

    /// Only remote acknowledgement. WorkspaceClient reports local Keychain
    /// and exact cache cleanup separately, even if either fails.
    func revokeRemoteAccess() async throws {
        _ = try await exchange(.leave, Data())
    }

    /// Preserve the direct client API for existing callers.
    func revokeSelf() async throws {
        try await revokeRemoteAccess()
        try forget()
    }

    func send(_ request: Data) async throws -> Data {
        try await exchange(.exchange, request)
    }

    private func exchange(_ command: Wire.Command, _ request: Data) async throws -> Data {
        guard request.count <= Wire.limit else { throw DeviceLinkError.large }
        guard let saved = credential, saved.peer.clientGrantValid else { throw DeviceLinkError.denied }
        guard saved.peer.expires > now() else {
            retire(saved, removeStored: remembered)
            throw DeviceLinkError.expired
        }
        let connection = try connect(saved.host, saved.port)
        let timeout = Wire.timeout(connection, seconds: 20)
        defer { timeout.cancel(); finish(connection) }
        return try await withTaskCancellationHandler {
            let key = try Wire.Identity(rawRepresentation: saved.identity)
            let (channel, _) = try await handshake(connection, id: saved.peer.id, identity: key, pin: saved.hostKey)
            try await channel.send(Data([command.rawValue]) + request, step: .request, on: connection)
            let response = try await channel.receive(.reply, on: connection)
            try check(connection)
            guard let status = response.first else { throw DeviceLinkError.invalid }
            if status != 0 {
                let error = DeviceLinkError(rawValue: status) ?? .invalid
                if error == .denied || error == .expired { retire(saved, removeStored: remembered) }
                throw error
            }
            guard saved.peer.expires > now() else {
                retire(saved, removeStored: remembered)
                throw DeviceLinkError.expired
            }
            peer?.lastSeen = now()
            return Data(response.dropFirst())
        } onCancel: { connection.cancel(.cancelled) }
    }

    private func connect(_ host: String, _ port: UInt16) throws -> DeviceLinkConnection {
        guard active == nil else { throw DeviceLinkError.busy }
        let ip = try Wire.address(host)
        guard port > 0, let endpoint = NWEndpoint.Port(rawValue: port) else { throw DeviceLinkError.invalid }
        let raw = NWConnection(host: .ipv4(ip), port: endpoint,
                               using: Wire.parameters(loopback: ip.rawValue == IPv4Address.loopback.rawValue))
        let connection = DeviceLinkConnection(raw, role: .client)
        active = connection
        return connection
    }

    private func check(_ connection: DeviceLinkConnection) throws {
        try Task.checkCancellation()
        guard active === connection else { throw CancellationError() }
    }

    private func finish(_ connection: DeviceLinkConnection) {
        connection.cancel()
        if active === connection {
            active = nil
            verification = nil
            pendingFingerprint = nil
        }
    }

    private func handshake(_ connection: DeviceLinkConnection, id: UUID, identity: Wire.Identity,
                           invitation: Data? = nil, pin: Data? = nil) async throws -> (Wire.Channel, Data) {
        if invitation != nil { pairingStage = "server hello read pending" }
        let greeting = try await Wire.read(from: connection)
        if invitation != nil { pairingStage = "server hello read" }
        guard let remote = try? JSONDecoder().decode(Wire.Hello.self, from: greeting),
              pin == nil || remote.identity == pin else { throw DeviceLinkError.invalid }
        let intro = Wire.ClientHello(device: .init(identity), id: id, pairing: invitation != nil)
        let bytes = try JSONEncoder().encode(intro)
        let channel = try Wire.Channel(local: identity, remote: remote, server: greeting, client: bytes,
                                       invitation: invitation)
        try check(connection)
        if invitation != nil { pairingStage = "client hello write pending" }
        try await Wire.write(bytes, to: connection)
        return (channel, remote.identity)
    }

    /// A device-local, independently random key protects the outbox. Neither
    /// this key nor a protected draft is part of the network handshake.
    private func localProtection() throws -> (SymmetricKey, Data) {
        guard let credential else { throw DeviceLinkError.denied }
        guard credential.peer.expires > now() else { throw DeviceLinkError.expired }
        let binding = Data("Chipmunk/Outbox/1/\(credential.peer.id.uuidString)".utf8) + credential.hostKey
        return (SymmetricKey(data: credential.localKey), binding)
    }

    func protect(_ payload: Data) throws -> Data {
        let (key, binding) = try localProtection()
        guard let envelope = try AES.GCM.seal(payload, using: key, authenticating: binding).combined
        else { throw DeviceLinkError.storage }
        return envelope
    }

    func unprotect(_ envelope: Data) throws -> Data {
        let (key, binding) = try localProtection()
        guard let box = try? AES.GCM.SealedBox(combined: envelope),
              let data = try? AES.GCM.open(box, using: key, authenticating: binding)
        else { throw DeviceLinkError.storage }
        return data
    }
}
