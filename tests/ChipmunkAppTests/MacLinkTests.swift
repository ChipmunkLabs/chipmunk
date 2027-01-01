import CryptoKit
import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor struct MacLinkTests {
    private func waitForInvite(_ host: MacHost) async throws -> (UInt16, String) {
        for _ in 0..<200 where host.code == nil && host.issue == nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(host.issue == nil)
        return (try #require(host.port), try #require(host.code))
    }

    private func pair(_ port: UInt16, _ code: String) async throws -> (MacPeer.Session, MacWire.Snapshot) {
        let request = MacWire.Request(action: .pair, name: "Companion")
        let reply = try await MacWire.exchange(request, port: port, recipient: "invite", key: MacWire.key(code))
        let secret = try #require(reply.sessionKey)
        return (.init(port: port, device: request.id, key: SymmetricKey(data: secret)), try #require(reply.snapshot))
    }

    @Test func oneUsePairMessageReplayConflictAndRevocationOverLoopback() async throws {
        let f = await WorkspaceModelFixture()
        let m = f.model, host = m.macHost
        defer { host.stop(); f.cleanup() }
        await m.newSession()
        let chat = try #require(m.current)
        m.draftPrompt = "host-only draft"
        host.start(m, sharing: .chat(chat.id), name: "Studio", writable: true)
        let (port, code) = try await waitForInvite(host)
        await #expect(throws: MacWire.Issue.denied) { try await self.pair(port, String(repeating: "F", count: 32)) }
        let (client, first) = try await pair(port, code)
        #expect(first.host == "Studio")
        #expect(first.messages.isEmpty && first.writable && host.code == nil)
        await #expect(throws: MacWire.Issue.denied) { try await self.pair(port, code) }

        let id = UUID()
        let send = MacWire.Request(action: .write, expected: first.revision, change: id, text: "regular-task")
        _ = try await client.send(send) // Simulate losing the response.
        try await f.finish()
        let replayed = try await client.send(send)
        #expect(replayed.acknowledged == id)
        #expect(m.current?.messages.count == 2)
        #expect(m.current?.messages.first?.id == id)
        #expect(m.current?.messages.last?.content.contains("saw-chat") == true)
        #expect(m.draftPrompt == "host-only draft")
        let saved = try await SessionStore(directory: f.directory.appendingPathComponent("sessions")).load(id: chat.id)
        #expect(saved.messages.map(\.id) == replayed.snapshot?.messages.map(\.id))
        var stale = send
        stale.change = UUID()
        await #expect(throws: MacWire.Issue.stale) { try await client.send(stale) }
        let following = try await client.send(.init(action: .read, cursor: saved.messages[0].position))
        #expect(following.snapshot?.messages.map(\.id) == [saved.messages[1].id])
        host.revoke(client.device)
        await #expect(throws: MacWire.Issue.denied) { try await client.send(.init(action: .read)) }
        #expect(host.devices.isEmpty)
        await m.newSession()
        #expect(host.port == nil)
    }

    @Test func readOnlyReconnectionKeepsIdentityAndRevision() async throws {
        let f = await WorkspaceModelFixture()
        let model = f.model, host = model.macHost
        defer { host.stop(); f.cleanup() }
        let id = try #require(model.artifacts.create(title: "Status", body: "First draft"))
        host.start(model, sharing: .artifact(id), name: "Mac", writable: false)
        let (port, code) = try await waitForInvite(host)
        let (client, first) = try await pair(port, code)
        var samples = [Double]()
        for _ in 0..<30 {
            // The actual protocol opens one fresh connection per exchange.
            let start = ProcessInfo.processInfo.systemUptime
            let reply = try await client.send(.init(action: .read))
            samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            #expect(reply.snapshot?.revision == first.revision && reply.snapshot?.writable == false)
            #expect(reply.snapshot?.document == "First draft")
        }
        samples.sort()
        #expect(host.devices.map(\.id) == [client.device])
        print(String(format: "Mac Link loopback read n=30 median %.2f ms p95 %.2f ms",
                     (samples[14] + samples[15]) / 2, samples[28]))
        host.revoke(client.device)
        await #expect(throws: MacWire.Issue.denied) { try await client.send(.init(action: .read)) }
    }

    @Test func sharingRequiresWritePermissionAndSeparatePluginGrant() async throws {
        let f = await WorkspaceModelFixture()
        let m = f.model, host = m.macHost
        defer { host.stop(); f.cleanup() }
        let id = try #require(m.artifacts.create(title: "Memo", body: "Open"))
        var account = PluginAccount(.brave)
        account.token = "test"
        try await m.plugins.connect(account, remember: false)
        host.start(m, sharing: .artifact(id), name: "Mac", writable: false)
        let (port, code) = try await waitForInvite(host)
        let (client, initial) = try await pair(port, code)
        #expect(initial.document == "Open" && initial.plugins == nil)
        await #expect(throws: MacWire.Issue.denied) {
            try await client.send(.init(action: .write, expected: initial.revision, change: UUID(), text: "Closed"))
        }
        await #expect(throws: MacWire.Issue.denied) { try await client.send(.init(action: .pause, plugin: .brave)) }
        #expect(m.artifacts.selected?.body == "Open" && m.plugins.enabled.contains(.brave))
        host.stop()
        host.start(m, sharing: .artifact(id), name: "Mac", writable: true, allowPause: true)
        let invite = try await waitForInvite(host)
        let (new, memo) = try await pair(invite.0, invite.1)
        _ = try await new.send(.init(action: .pause, plugin: .brave))
        #expect(!m.plugins.enabled.contains(.brave))
        let edit = MacWire.Request(action: .write, expected: memo.revision, change: UUID(), text: "Closed")
        _ = try await new.send(edit)
        _ = try await new.send(edit)
        #expect(m.artifacts.selected?.revisions.map(\.body) == ["Open", "Closed"])
        #expect(m.artifacts.selected?.revisions.last?.id == edit.change)
    }

    @Test func clientKeepsConflictingDraftAndDropsRemoteDataOnRevocation() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        let m = f.model, host = m.macHost, peer = MacPeer()
        defer { host.stop(); f.cleanup() }
        let id = try #require(m.artifacts.create(title: "Memo", body: "A"))
        host.start(m, sharing: .artifact(id), name: "Mac", writable: true)
        let (port, code) = try await waitForInvite(host)
        await peer.connect(code: code, port: port, name: "Laptop")
        #expect(peer.online && peer.draft == "A")
        peer.draft = "My edit"
        m.artifacts.edit(id, body: "Changed at host")
        m.artifacts.flush()
        await peer.submit()
        #expect(peer.issue == .stale)
        await peer.refresh()
        #expect(peer.conflict && peer.draft == "My edit" && peer.document == "Changed at host")
        #expect(!peer.ready)
        peer.discardDraft()
        peer.draft = "New edit"
        await peer.submit()
        #expect(m.artifacts.selected?.body == "New edit" && !peer.editing)
        let restored = ArtifactLibrary(directory: f.directory.appendingPathComponent("workspace"))
        #expect(restored.items.first?.body == "New edit")
        host.revoke(try #require(host.devices.first?.id))
        await peer.refresh()
        #expect(peer.issue == .denied && !peer.connected && peer.document.isEmpty && peer.draft.isEmpty)
    }

    @Test func framingRejectsCrossDirectionAndUnknownVersions() throws {
        let key = SymmetricKey(size: .bits128)
        let message = MacWire.Request(action: .read)
        let sealed = try MacWire.Packet.seal(message, recipient: "invite", key: key, reply: false)
        let packet = try MacWire.Packet(sealed)
        #expect(try packet.open(MacWire.Request.self, key: MacWire.key(MacWire.code(key)), reply: false).id == message.id)
        #expect(throws: (any Error).self) { try packet.open(MacWire.Request.self, key: key, reply: true) }
        #expect(throws: MacWire.Issue.invalid) { try MacWire.Packet(Data("wrong\n".utf8)) }
    }

    private func editFixture(_ fixture: WorkspaceModelFixture, _ project: ScratchProject,
                             writable: Bool = true) async throws -> (ProjectFolderScope, String, UInt16, String) {
        try project.write("Example.swift", "let a = 1\n")
        let model = fixture.model
        await model.newSession()
        let id = try #require(model.current?.id)
        model.coding.open(project.url)
        for _ in 0..<350 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!model.coding.reading)
        let root = try #require(model.coding.root)
        model.macHost.start(model, sharing: .chat(id), name: "Studio", writable: writable)
        let invite = try await waitForInvite(model.macHost)
        return (root, id, invite.0, invite.1)
    }

    @Test func oneSelectedMacReviewsAnExactEditAndReplayNeverAppliesTwice() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        let project = ScratchProject()
        let m = f.model, host = m.macHost, actions = m.projectActions
        defer { host.stop(); project.cleanup(); f.cleanup() }
        let (root, chat, port, invitation) = try await editFixture(f, project)
        let (first, _) = try await pair(port, invitation)
        host.invite()
        let (other, _) = try await pair(port, try #require(host.code))
        let edit = try ProjectEdit(file: root.read("Example.swift"), replacement: "let a = 2\n")
        try actions.request(.edit(edit), root: root, session: chat)
        let pending = try #require(actions.pending)
        let initial = try await first.send(.init(action: .read))
        #expect(initial.snapshot?.edit == nil)
        try host.shareEdit(pending.id, with: first.device)
        let firstReply = try await first.send(.init(action: .read))
        let offer = try #require(firstReply.snapshot?.edit)
        #expect(offer.patch == edit.patch.text && offer.filename == edit.file.id)
        #expect(offer.id != pending.id && offer.project == project.url.lastPathComponent)
        let otherReply = try await other.send(.init(action: .read))
        #expect(otherReply.snapshot?.edit == nil)
        let answer = MacWire.Request(action: .decide, change: offer.id, approve: true)
        await #expect(throws: MacWire.Issue.stale) { try await other.send(answer) }
        var changed = answer
        changed.text = "unexpected content"
        let invalid = changed
        await #expect(throws: MacWire.Issue.invalid) { try await first.send(invalid) }
        #expect(try root.read(edit.file.id).sameVersion(as: edit.file))
        let applied = try await first.send(answer)
        #expect(applied.acknowledged == offer.id && applied.snapshot?.outcome?.status == .applied)
        let replay = try await first.send(answer)
        #expect(replay.snapshot?.outcome == applied.snapshot?.outcome && replay.snapshot?.edit == nil)
        #expect(try root.read(edit.file.id).text == edit.replacement)
        #expect(actions.pending == nil && host.review == nil)
        #expect(actions.events.filter { $0.label == "Applied" }.count == 1)
        #expect(actions.events.contains { $0.detail.contains("paired Mac") })
        let otherStatus = try await other.send(.init(action: .read))
        #expect(otherStatus.snapshot?.outcome == nil)
    }

    @Test func macLinkWithdrawDuringEligibilityConsumesButNeverAppliesOldDecision() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true), project = ScratchProject()
        let model = fixture.model, host = model.macHost, actions = model.projectActions
        let latch = PairedApprovalEligibilityLatch()
        defer { latch.release(); actions.approvalEligibilityCheckpoint = nil; host.stop(); project.cleanup(); fixture.cleanup() }
        let (root, session, port, invitation) = try await editFixture(fixture, project)
        let (client, _) = try await pair(port, invitation)
        let edit = try ProjectEdit(file: root.read("Example.swift"), replacement: "let a = 42\n")
        try actions.request(.edit(edit), root: root, session: session)
        let pending = try #require(actions.pending)
        try host.shareEdit(pending.id, with: client.device)
        let read = try await client.send(.init(action: .read))
        let offer = try #require(read.snapshot?.edit)
        actions.approvalEligibilityCheckpoint = { await latch.pause() }
        let command = MacWire.Request(action: .decide, change: offer.id, approve: true)
        let attempted = Task { try await client.send(command) }
        defer { attempted.cancel() }
        for _ in 0..<300 where !latch.entered { try await Task.sleep(for: .milliseconds(5)) }
        try #require(latch.entered)
        #expect(host.review == nil && host.decidingReview?.offer.id == offer.id)
        host.withdrawEdit(offer.id)
        latch.release()
        let closed = try await attempted.value
        #expect(closed.acknowledged == offer.id && closed.snapshot?.outcome?.status == .closed)
        #expect(host.decidingReview == nil)
        #expect(try root.read(edit.file.id).sameVersion(as: edit.file))
        #expect(!actions.events.contains { $0.requestID == pending.id && $0.label == "Applied" })
        let later = try await client.send(.init(action: .read))
        #expect(later.snapshot?.edit == nil && later.snapshot?.outcome?.status == .closed)
        let replay = try await client.send(command)
        #expect(replay.snapshot?.outcome?.status == .closed)
        #expect(try root.read(edit.file.id).sameVersion(as: edit.file))
        actions.approvalEligibilityCheckpoint = nil
        for _ in 0..<350 where model.coding.reading { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!model.coding.reading)
        if actions.pending == nil { try actions.request(.edit(edit), root: root, session: session) }
        let next = try #require(actions.pending)
        try host.shareEdit(next.id, with: client.device)
        let nextRead = try await client.send(.init(action: .read))
        let nextOffer = try #require(nextRead.snapshot?.edit)
        let secondLatch = PairedApprovalEligibilityLatch()
        defer { secondLatch.release() }
        actions.approvalEligibilityCheckpoint = { await secondLatch.pause() }
        let revokedAttempt = Task { try await client.send(.init(action: .decide, change: nextOffer.id, approve: true)) }
        defer { revokedAttempt.cancel() }
        for _ in 0..<300 where !secondLatch.entered { try await Task.sleep(for: .milliseconds(5)) }
        try #require(secondLatch.entered)
        host.revoke(client.device)
        secondLatch.release()
        await #expect(throws: MacWire.Issue.denied) { try await revokedAttempt.value }
        #expect(host.decidingReview == nil && host.review == nil)
        #expect(try root.read(edit.file.id).sameVersion(as: edit.file))
        #expect(!actions.events.contains { $0.requestID == next.id && $0.label == "Applied" })
        actions.approvalEligibilityCheckpoint = nil
    }

    @Test func withdrawDeclineStaleContentAndCommandCannotAuthorizeAnEdit() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        let remote = await WorkspaceModelFixture()
        let project = ScratchProject()
        let m = f.model, host = m.macHost, actions = m.projectActions, peer = remote.model.macPeer
        defer { host.stop(); peer.disconnect(notify: false); project.cleanup(); f.cleanup(); remote.cleanup() }
        let (root, chat, port, invitation) = try await editFixture(f, project)
        await peer.connect(code: invitation, port: port, name: "Laptop")
        let device = try #require(host.devices.first?.id)
        let edit = try ProjectEdit(file: root.read("Example.swift"), replacement: "let a = 3\n")
        try actions.request(.edit(edit), root: root, session: chat)
        let pending = try #require(actions.pending)
        try host.shareEdit(pending.id, with: device)
        await peer.refresh()
        let old = try #require(peer.view?.edit)
        #expect(PetSignal.read(remote.model, now: .now).contains { $0.page == .mac && $0.state == .waiting })
        host.withdrawEdit(old.id)
        await peer.respond(to: old, approve: true)
        #expect(peer.view?.outcome?.status == .closed && actions.pending?.id == pending.id)
        try host.shareEdit(pending.id, with: device)
        await peer.refresh()
        let offer = try #require(peer.view?.edit)
        #expect(offer.id != old.id)
        await peer.respond(to: offer, approve: false)
        #expect(peer.view?.outcome?.status == .declined && actions.pending == nil)
        #expect(try root.read(edit.file.id).sameVersion(as: edit.file))
        let preset = try #require(ProjectCheck.python.process(in: root))
        try actions.request(.check(preset), root: root, session: chat)
        let command = try #require(actions.pending)
        #expect(throws: MacWire.Issue.denied) { try host.shareEdit(command.id, with: device) }
        #expect(!(await actions.approve(command.id, model: m, paired: true)))
        #expect(actions.checking == nil)
        actions.discard()
        for _ in 0..<350 where m.coding.reading { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!m.coding.reading)
        try actions.request(.edit(edit), root: root, session: chat)
        try host.shareEdit(try #require(actions.pending?.id), with: device)
        await peer.refresh()
        let stale = try #require(peer.view?.edit)
        try project.write("Example.swift", "owner edit")
        await peer.respond(to: stale, approve: true)
        #expect(peer.view?.outcome?.status == .inspect && actions.issue != nil)
        #expect(try root.read(edit.file.id).text == "owner edit")
    }

    @Test func readOnlyExpiredAndRevokedLinksCannotReview() async throws {
        let f = await WorkspaceModelFixture()
        let project = ScratchProject()
        let m = f.model, host = m.macHost
        defer { host.stop(); project.cleanup(); f.cleanup() }
        let (root, chat, port, invitation) = try await editFixture(f, project, writable: false)
        let (peer, _) = try await pair(port, invitation)
        let edit = try ProjectEdit(file: root.read("Example.swift"), replacement: "new")
        try m.projectActions.request(.edit(edit), root: root, session: chat)
        let pending = try #require(m.projectActions.pending)
        #expect(throws: MacWire.Issue.denied) { try host.shareEdit(pending.id, with: peer.device) }
        host.stop()
        host.start(m, sharing: .chat(chat), name: "Studio", writable: true)
        let fresh = try await waitForInvite(host)
        let (next, _) = try await pair(fresh.0, fresh.1)
        #expect(throws: MacWire.Issue.denied) { try host.shareEdit(pending.id, with: next.device, at: pending.expires) }
        try host.shareEdit(pending.id, with: next.device)
        let id = try #require(host.review?.offer.id)
        host.revoke(next.device)
        #expect(host.review == nil)
        await #expect(throws: MacWire.Issue.denied) { try await next.send(.init(action: .decide, change: id, approve: true)) }
        #expect(try root.read(edit.file.id).sameVersion(as: edit.file))
    }
}
