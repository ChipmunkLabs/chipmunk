import Foundation
import Vision
import Testing
@testable import ChipmunkApp

/// Synthetic, memory-only participants. The only socket destination is 127.0.0.1.
@MainActor
struct DeviceLinkTests {
    private typealias Wire = DeviceLinkWire

    private func waitUntil(_ ready: () -> Bool) async throws {
        for _ in 0..<400 where !ready() { try await Task.sleep(for: .milliseconds(5)) }
        try #require(ready())
    }

    private func waitForPort(_ host: DeviceLinkHost) async throws -> UInt16 {
        try await waitUntil { host.port != nil || host.issue != nil }
        #expect(host.issue == nil)
        return try #require(host.port)
    }

    private func request(_ host: DeviceLinkHost, _ client: DeviceLinkClient, remember: Bool = false) async throws
        -> (String, DeviceLinkHost.Pending, Task<Void, Error>) {
        let port = try await waitForPort(host)
        host.invite()
        let code = try #require(host.code)
        let operation = Task {
            try await client.pair(host: "127.0.0.1", port: port, code: code, name: "Test phone", remember: remember)
        }
        var handedOff = false
        defer { if !handedOff { operation.cancel() } }
        try await waitUntil { host.pending != nil && client.verification != nil }
        let pending = try #require(host.pending)
        #expect(host.code == nil && host.invitationExpires == nil)
        #expect(pending.verification == client.verification)
        #expect(pending.name == "Test phone")
        #expect(client.pendingFingerprint == host.fingerprint)
        #expect(client.peer == nil && client.fingerprint == nil)
        handedOff = true
        return (code, pending, operation)
    }

    private func pair(_ host: DeviceLinkHost, _ client: DeviceLinkClient, access: DeviceLinkAccess = .read,
                      remember: Bool = false) async throws -> DeviceLinkPeer {
        let (_, pending, operation) = try await request(host, client, remember: remember)
        host.approve(pending.id, access: access)
        try await operation.value
        #expect(client.hostName == "Test Mac")
        #expect(client.fingerprint == host.fingerprint)
        #expect(client.verification == nil && client.pendingFingerprint == nil)
        let peer = try #require(client.peer)
        #expect(peer.access == access)
        #expect(host.isAuthorized(peer))
        return peer
    }

    @Test func generatedQRDecodesARealSyntheticHostInviteButStillRequiresSeparateMacApproval() async throws {
        let host = DeviceLinkHost(store: .memory()), client = DeviceLinkClient(store: .memory())
        defer { host.stop() }
        host.start(name: "Test Mac", port: 0)
        let port = try await waitForPort(host)
        host.invite()
        let code = try #require(host.code), expiry = try #require(host.invitationExpires)
        let payload = try DeviceLinkInvitationPayload(address: "127.0.0.1", port: port, code: code, expires: expiry)
        let image = try #require(DeviceLinkInvitationQR.image(payload))
        let detector = VNDetectBarcodesRequest()
        detector.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([detector])
        let text = try #require(detector.results?.first?.payloadStringValue)
        let imported = try DeviceLinkInvitationPayload.decode(text)
        #expect(imported == payload && host.pending == nil && host.devices.isEmpty)
        #expect(client.peer == nil && client.verification == nil)
        // Explicit Pair follows the same encrypted one-use enrollment, not
        // a secret-bearing URL or an automatic control grant.
        let operation = Task {
            try await client.pair(host: imported.address, port: imported.port, code: imported.code,
                                  name: "Test phone", remember: false)
        }
        try await waitUntil { host.pending != nil && client.verification != nil }
        let pending = try #require(host.pending)
        #expect(host.code == nil && host.invitationExpires == nil)
        #expect(host.devices.isEmpty && client.peer == nil)
        #expect(pending.verification == client.verification)
        #expect(client.pendingFingerprint == host.fingerprint)
        host.approve(pending.id, access: .read)
        try await operation.value
        #expect(client.peer?.access == .read && host.devices.count == 1)
        let replay = DeviceLinkClient(store: .memory())
        await #expect(throws: DeviceLinkError.denied) {
            try await replay.pair(host: imported.address, port: imported.port, code: imported.code,
                                  name: "Test replay", remember: false)
        }
        // A canceled replacement code is never available to new QR creation.
        host.invite()
        #expect(host.invitationExpires != nil)
        host.cancelInvitation()
        #expect(host.code == nil && host.invitationExpires == nil)
    }

    @Test func stopDuringEnrollmentSettlesClientAndAllowsFreshHostPairing() async throws {
        let host = DeviceLinkHost(store: .memory()), client = DeviceLinkClient(store: .memory())
        defer { host.stop(); client.disconnect() }
        host.start(name: "Test Mac", port: 0)
        let (_, pending, operation) = try await request(host, client)
        defer { operation.cancel() }
        #expect(host.pending?.id == pending.id && client.verification != nil)
        host.stop()
        await #expect(throws: (any Error).self) { try await operation.value }
        #expect(host.pending == nil && host.devices.isEmpty && client.peer == nil && client.verification == nil)
        host.start(name: "Test Mac", port: 0)
        let peer = try await pair(host, client, access: .control)
        host.handler = { payload, _ in payload }
        #expect(try await client.send(Data([19, 20, 21])) == Data([19, 20, 21]))
        #expect(host.isAuthorized(peer))
    }

    @Test func oneUseCodeRequiresNamedApprovalAndCannotBeReplayed() async throws {
        let host = DeviceLinkHost(store: .memory()), client = DeviceLinkClient(store: .memory())
        defer { host.stop() }
        host.start(name: "Test Mac", port: 0)
        let port = try await waitForPort(host)
        host.invite()
        let code = try #require(host.code)
        let wrong = (code.first == "A" ? "B" : "A") + code.dropFirst()
        await #expect(throws: DeviceLinkError.denied) {
            try await client.pair(host: "127.0.0.1", port: port, code: wrong, name: "Rejected", remember: false)
        }
        #expect(host.pending == nil && host.code == code)
        let (consumed, pending, operation) = try await request(host, client)
        host.approve(UUID(), access: .control)
        #expect(host.devices.isEmpty && host.pending != nil)
        host.decline(pending.id)
        await #expect(throws: DeviceLinkError.denied) { try await operation.value }
        #expect(client.peer == nil && client.verification == nil)
        await #expect(throws: DeviceLinkError.denied) {
            try await client.pair(host: "127.0.0.1", port: port, code: consumed, name: "Replay", remember: false)
        }
        #expect(host.devices.isEmpty)
        let (_, second, canceled) = try await request(host, client)
        client.disconnect()
        host.approve(second.id, access: .control)
        await #expect(throws: (any Error).self) { try await canceled.value }
        #expect(client.peer == nil && client.pendingFingerprint == nil)
        #expect(host.devices.isEmpty)
    }

    @Test func readAndControlUseIndependentGrantsAndRevocation() async throws {
        let host = DeviceLinkHost(store: .memory())
        let reader = DeviceLinkClient(store: .memory()), editor = DeviceLinkClient(store: .memory())
        defer { host.stop() }
        var calls: [UUID] = []
        var ended: [UUID] = []
        host.onRevoke = { ended.append($0) }
        host.handler = { payload, peer in
            calls.append(peer.id)
            return peer.access == .read ? Data([1]) : payload
        }
        host.start(name: "Test Mac", port: 0)
        let first = try await pair(host, reader)
        let second = try await pair(host, editor, access: .control)
        #expect(try await reader.send(Data([7])) == Data([1]))
        #expect(try await editor.send(Data([7])) == Data([7]))
        host.revoke(first.id)
        await #expect(throws: DeviceLinkError.denied) { try await reader.send(Data()) }
        #expect(reader.peer == nil)
        #expect(try await editor.send(Data([8])) == Data([8]))
        #expect(calls == [first.id, second.id, second.id])
        try await editor.revokeSelf()
        #expect(ended == [first.id, second.id])
        #expect(host.devices.isEmpty && editor.peer == nil)
    }

    @Test func rememberedDevicesAreLibraryScopedAndOutboxKeysAreLocal() async throws {
        let store = DeviceLinkStore.memory()
        let host = DeviceLinkHost(store: store, libraryID: "A")
        let client = DeviceLinkClient(store: store)
        defer { host.stop() }
        host.start(name: "Test Mac", port: 0, remember: true)
        let old = try await pair(host, client, remember: true)
        let text = Data("synthetic draft".utf8)
        let sealed = try client.protect(text)
        #expect(sealed != text)
        #expect(throws: DeviceLinkError.storage) { try client.unprotect(sealed.dropLast()) }
        client.disconnect()
        host.stop()

        let other = DeviceLinkHost(store: store, libraryID: "B")
        defer { other.stop() }
        #expect(try !other.restore())
        other.forgetAll()

        let resumed = DeviceLinkHost(store: store, libraryID: "A")
        defer { resumed.stop() }
        resumed.handler = { payload, _ in payload }
        #expect(try resumed.restore())
        _ = try await waitForPort(resumed)
        #expect(!resumed.isAuthorized(old))
        let restored = DeviceLinkClient(store: store)
        #expect(try restored.restore())
        #expect(try restored.unprotect(sealed) == text)
        #expect(try await restored.send(text) == text)
        let temporary = DeviceLinkClient(store: store)
        _ = try await pair(resumed, temporary)
        #expect(throws: DeviceLinkError.storage) { try temporary.unprotect(sealed) }
        resumed.revoke(old.id)
        await #expect(throws: DeviceLinkError.denied) { try await restored.send(Data()) }
        #expect(try !restored.restore())
        resumed.stop()
        #expect(try resumed.restore())
        _ = try await waitForPort(resumed)
        #expect(resumed.devices.map(\.id) == [temporary.peer?.id].compactMap { $0 })
        resumed.forgetAll()
        #expect(try !resumed.restore())
    }

    @Test func staleInvitesDecisionsAndDeviceKeysExpire() async throws {
        var clock = Date()
        let host = DeviceLinkHost(store: .memory(), now: { clock })
        let client = DeviceLinkClient(store: .memory(), now: { clock })
        defer { host.stop() }
        host.start(name: "Test Mac", port: 0)
        let port = try await waitForPort(host)
        host.invite()
        let old = try #require(host.code)
        clock.addTimeInterval(301)
        await #expect(throws: DeviceLinkError.denied) {
            try await client.pair(host: "127.0.0.1", port: port, code: old, name: "Expired", remember: false)
        }
        let (_, pending, decision) = try await request(host, client)
        clock.addTimeInterval(121)
        host.approve(pending.id, access: .read)
        await #expect(throws: DeviceLinkError.denied) { try await decision.value }
        let peer = try await pair(host, client, remember: true)
        clock = peer.expires
        #expect(!host.isAuthorized(peer))
        await #expect(throws: DeviceLinkError.expired) { try await client.send(Data()) }
        #expect(try !client.restore())
    }

    @Test func limitsAndRevocationDuringAnActiveRequest() async throws {
        let host = DeviceLinkHost(store: .memory()), client = DeviceLinkClient(store: .memory())
        defer { host.stop() }
        host.start(name: "Test Mac", port: 0)
        let peer = try await pair(host, client)
        let oversized = Data(repeating: 3, count: Wire.limit + 1)
        host.handler = { payload, _ in payload }
        let bounded = Data(oversized.dropLast())
        let reply = try await client.send(bounded)
        #expect(reply.count == Wire.limit && reply.last == 3)
        await #expect(throws: DeviceLinkError.large) { try await client.send(oversized) }
        host.handler = { _, _ in oversized }
        await #expect(throws: DeviceLinkError.large) { try await client.send(Data()) }
        var started = false
        host.handler = { _, _ in
            started = true
            try await Task.sleep(for: .seconds(10))
            return Data([99])
        }
        let operation = Task { try await client.send(Data()) }
        try await waitUntil { started }
        host.revoke(peer.id)
        await #expect(throws: (any Error).self) { try await operation.value }
        await #expect(throws: DeviceLinkError.denied) { try await client.send(Data()) }
    }

    @Test func framingBindsDirectionAndFreshChallenges() throws {
        let a = Wire.Identity(), b = Wire.Identity()
        let hello = Wire.Hello(b)
        let server = try JSONEncoder().encode(hello)
        let intro = Wire.ClientHello(device: .init(a), id: UUID(), pairing: false)
        let client = try JSONEncoder().encode(intro)
        let sender = try Wire.Channel(local: a, remote: hello, server: server, client: client, invitation: nil)
        let receiver = try Wire.Channel(local: b, remote: intro.device, server: server, client: client, invitation: nil)
        let fresh = try JSONEncoder().encode(Wire.Hello(b))
        let next = try Wire.Channel(local: b, remote: intro.device, server: fresh, client: client, invitation: nil)
        let frame = try sender.seal(Data([8]), step: .request)
        #expect(try receiver.open(frame, step: .request) == Data([8]))
        #expect(throws: DeviceLinkError.invalid) { try receiver.open(frame, step: .reply) }
        #expect(throws: DeviceLinkError.invalid) { try next.open(frame, step: .request) }
        #expect(throws: DeviceLinkError.invalid) { try receiver.open(frame.dropLast(), step: .request) }
    }

    @Test func endpointAndInviteValidation() throws {
        for ip in ["127.0.0.1", "192.168.2.1", "10.0.0.2", "100.64.0.1", "172.31.255.1"] {
            _ = try Wire.address(ip)
        }
        for ip in ["0.0.0.0", "198.51.100.1", "host.local", "172.32.0.1", "127.1", "10.0.0.1:33", "100.128.0.1"] {
            #expect(throws: DeviceLinkError.invalid) { try Wire.address(ip) }
        }
        let key = Data(0..<16)
        #expect(try Wire.invitationKey(" \n" + Wire.format(key).lowercased()) == key)
        #expect(throws: DeviceLinkError.denied) { try Wire.invitationKey("not a key") }
        #expect(throws: DeviceLinkError.invalid) { try Wire.label("Name\nFake") }
    }
}
