import Foundation
import ChipmunkCore
import Testing
@testable import ChipmunkApp

@MainActor
struct WorkspaceSyncTests {
    private struct FixtureWaitFailure: Error, CustomStringConvertible { let description: String }
    private func wait(_ label: String = "fixture condition", diagnostic: () -> String = { "" }, _ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        guard condition() else {
            let fds = (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1
            throw FixtureWaitFailure(description: "Timed out waiting for \(label); open process descriptors: \(fds). \(diagnostic())")
        }
    }

    private func pair(_ host: DeviceLinkHost, _ client: DeviceLinkClient, access: DeviceLinkAccess) async throws -> DeviceLinkPeer {
        try await wait("pair listener ready", diagnostic: { "hosting=\(host.hosting), issue=\(host.issue ?? "none")" }) { host.port != nil }
        host.invite()
        let code = try #require(host.code)
        let port = try #require(host.port)
        var earlyFailure: String?
        let task = Task { @MainActor in
            do { try await client.pair(host: "127.0.0.1", port: port, code: code, name: "Fixture", remember: false) }
            catch {
                earlyFailure = String(describing: error)
                throw error
            }
        }
        defer { task.cancel() }
        try await wait("pair verification", diagnostic: { "hosting=\(host.hosting), issue=\(host.issue ?? "none"), accepted=\(host.acceptedConnectionCount), hostStage=\(host.handshakeStage), hostFailure=\(host.handshakeFailure ?? "none"), clientStage=\(client.pairingStage), pending=\(host.pending != nil), clientVerified=\(client.verification != nil), earlyFailure=\(earlyFailure ?? "none")" }) {
            (host.pending != nil && client.verification != nil) || earlyFailure != nil
        }
        if let failure = earlyFailure {
            throw FixtureWaitFailure(description: "Pair failed before verification: \(failure); accepted connections: \(host.acceptedConnectionCount), host issue: \(host.issue ?? "none")")
        }
        let pending = try #require(host.pending)
        #expect(pending.verification == client.verification)
        host.approve(pending.id, access: access)
        try await task.value
        return try #require(client.peer)
    }

    private func call(_ client: DeviceLinkClient, _ request: SyncRequest) async throws -> SyncResponse {
        var optedIn = request
        optedIn.liveCodingShares = true
        optedIn.liveCodingDiagnostics = true
        optedIn.liveGuidedCodingProgress = true
        optedIn.codingEvidenceV2 = true
        optedIn.liveSourceExcerpts = true
        optedIn.liveGitStatus = true
        return try await legacyCall(client, optedIn)
    }

    private func legacyCall(_ client: DeviceLinkClient, _ request: SyncRequest) async throws -> SyncResponse {
        try await SyncCodec.response(client.send(SyncCodec.encode(request)), for: request)
    }

    @Test func pairedApprovalWithdrawnDuringEligibilityCannotApplyOrReuseGrant() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true), project = ScratchProject()
        let model = fixture.model, host = model.workspaceHost, actions = model.projectActions
        let latch = PairedApprovalEligibilityLatch()
        defer { latch.release(); actions.approvalEligibilityCheckpoint = nil; host.transport.stop(); project.cleanup(); fixture.cleanup() }
        try project.write("Eligibility.swift", "let value = 1\n")
        await model.newSession()
        let session = try #require(model.current?.id)
        model.coding.open(project.url)
        try await wait { !model.coding.reading }
        let root = try #require(model.coding.root)
        let edit = try ProjectEdit(file: root.read("Eligibility.swift"), replacement: "let value = 2\n")
        try actions.request(.edit(edit), root: root, session: session)
        let pending = try #require(actions.pending)
        host.prepare(); host.transport.start(name: "Synthetic approval host", port: 0)
        let client = DeviceLinkClient(store: .memory())
        let projection = try await pair(host.transport, client, access: .control)
        let peer = try #require(host.transport.devices.first(where: { $0.id == projection.id }))
        try host.shareEdit(pending.id, with: peer)
        let offer = try #require(host.offer)
        let ref = SyncRef(area: .code, id: "offer:" + offer.id.uuidString)
        let response = try await call(client, SyncRequest(operation: .document, ref: ref))
        let doc = try #require(response.document)
        let command = doc.command(.approve)
        actions.approvalEligibilityCheckpoint = { await latch.pause() }
        let attempted = Task { try await call(client, SyncRequest(operation: .perform, command: command)) }
        defer { attempted.cancel() }
        try await wait("owner withdrawal eligibility checkpoint") { latch.entered }
        host.withdraw()
        latch.release()
        let result = try await attempted.value
        let receipt = try #require(result.receipt)
        #expect(receipt.problem != nil)
        #expect(host.offer == nil)
        #expect(try root.read(edit.file.id).sameVersion(as: edit.file))
        #expect(!actions.events.contains { $0.requestID == pending.id && $0.label == "Applied" })
        let replay = try await call(client, SyncRequest(operation: .perform, command: command))
        #expect(replay.receipt == receipt)
        #expect(try root.read(edit.file.id).sameVersion(as: edit.file))
        // A distinct fresh offer can also be revoked while preflight is
        // held. The authenticated device's pending network call must not
        // dispatch the edit or return a successful receipt after revocation.
        actions.approvalEligibilityCheckpoint = nil
        try await wait("settled project before fresh peer offer") { !model.coding.reading }
        if actions.pending == nil { try actions.request(.edit(edit), root: root, session: session) }
        let next = try #require(actions.pending)
        try host.shareEdit(next.id, with: peer)
        let nextRef = SyncRef(area: .code, id: "offer:" + (try #require(host.offer)).id.uuidString)
        let nextResponse = try await call(client, SyncRequest(operation: .document, ref: nextRef))
        let nextDoc = try #require(nextResponse.document)
        let secondLatch = PairedApprovalEligibilityLatch()
        defer { secondLatch.release() }
        actions.approvalEligibilityCheckpoint = { await secondLatch.pause() }
        let revokedAttempt = Task { try await call(client, SyncRequest(operation: .perform, command: nextDoc.command(.approve))) }
        defer { revokedAttempt.cancel() }
        try await wait("peer revocation eligibility checkpoint") { secondLatch.entered }
        host.transport.revoke(peer.id)
        secondLatch.release()
        if let response = try? await revokedAttempt.value { #expect(response.receipt?.problem != nil) }
        #expect(try root.read(edit.file.id).sameVersion(as: edit.file))
        #expect(!actions.events.contains { $0.requestID == next.id && $0.label == "Applied" })
        #expect(host.offer == nil)
        actions.approvalEligibilityCheckpoint = nil
    }

    @Test func selectedGitStatusSnapshotIsExactPeerScopedRedactedAndRevokedOnSameKindByteChange() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true), project = ScratchProject()
        let model = fixture.model, host = model.workspaceHost
        defer { host.transport.stop(); project.cleanup(); fixture.cleanup() }
        let privateBranch = "synthetic-private-branch", selectedPath = "Selected.swift", excludedPath = "Unselected.swift"
        let privateText = "PRIVATE_SELECTED_SOURCE_CONTENT", otherText = "PRIVATE_UNSELECTED_SOURCE_CONTENT"
        // ScratchProject creates its disposable root on its first write.
        try project.write(selectedPath, "first selected\n")
        try project.write(excludedPath, "first unselected\n")
        _ = try await project.git(["init", "--quiet", "--initial-branch=\(privateBranch)"])
        _ = try await project.git(["add", "--", selectedPath, excludedPath])
        let tree = try await project.git(["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let commit = try await project.git(["-c", "user.name=Synthetic Fixture", "-c", "user.email=fixture@example.invalid",
                                            "commit-tree", tree, "-m", "synthetic status fixture"]).trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await project.git(["update-ref", "refs/heads/\(privateBranch)", commit])
        try project.write(selectedPath, privateText + "\n")
        try project.write(excludedPath, otherText + "\n")
        await model.newSession()
        model.coding.open(project.url)
        try await wait { !model.coding.reading && model.coding.root != nil }
        let root = try #require(model.coding.root)
        let service = try ProjectGitChanges(root: root)
        let source = try await service.capture(includeCandidates: false)
        let chosen = try #require(source.rows.first(where: { $0.path == selectedPath && $0.layer == .unstaged }))
        #expect(source.rows.contains(where: { $0.path == excludedPath }))
        host.prepare()
        host.transport.start(name: "Synthetic Git host", port: 0)
        let monitor = DeviceLinkClient(store: .memory()), other = DeviceLinkClient(store: .memory())
        let projected = try await pair(host.transport, monitor, access: .codingMonitor)
        let peer = try #require(host.transport.devices.first(where: { $0.id == projected.id }))
        _ = try await pair(host.transport, other, access: .read)
        let preview = try await host.prepareGitShare(service: service, source: source, selection: [chosen], includeBranch: false, with: peer)
        #expect(preview.projection.rows.map(\.path) == [selectedPath])
        #expect(preview.projection.branch == nil)
        let ref = preview.projection.ref
        await #expect(throws: SyncProblem.missing) { try await call(monitor, SyncRequest(operation: .document, ref: ref)) }
        try await host.confirmGitShare(preview.id)
        await #expect(throws: SyncProblem.stale) { try await host.confirmGitShare(preview.id) }
        let catalogReply = try await call(monitor, SyncRequest(operation: .catalog))
        let catalog = try #require(catalogReply.catalog)
        #expect(catalog.entries.contains(where: { $0.ref == ref && $0.ref.isLiveCodingDetail }))
        #expect(!String(decoding: try SyncCodec.encode(catalog), as: UTF8.self).contains(selectedPath))
        let otherCatalog = try #require(try await call(other, SyncRequest(operation: .catalog)).catalog)
        #expect(!otherCatalog.entries.contains(where: { $0.ref == ref }))
        await #expect(throws: SyncProblem.missing) { try await call(other, SyncRequest(operation: .document, ref: ref)) }
        var older = SyncRequest(operation: .document, ref: ref)
        older.liveCodingShares = true; older.liveCodingDiagnostics = true; older.liveGuidedCodingProgress = true
        older.liveSourceExcerpts = true; older.codingEvidenceV2 = true
        await #expect(throws: SyncProblem.missing) { try await legacyCall(monitor, older) }
        let documentReply = try await call(monitor, SyncRequest(operation: .document, ref: ref))
        let document = try #require(documentReply.document)
        #expect(document.actions.isEmpty && WorkspaceClient.monitorDocumentValid(document))
        #expect(document.gitStatus?.rows.map(\.path) == [selectedPath])
        #expect(document.gitStatus?.rows.first?.kind == .modified)
        #expect(document.gitStatus?.branch == nil)
        let wire = String(decoding: try SyncCodec.encode(document), as: UTF8.self)
        for excluded in [root.url.path, excludedPath, privateText, otherText, privateBranch, commit, source.id.uuidString] {
            #expect(!wire.contains(excluded))
        }
        await #expect(throws: SyncProblem.denied) {
            try await call(monitor, SyncRequest(operation: .perform, command: document.command(.edit, text: "forged Git action")))
        }
        try project.write(selectedPath, "same status kind, different exact bytes\n")
        await #expect(throws: SyncProblem.missing) { try await call(monitor, SyncRequest(operation: .document, ref: ref)) }
        #expect(host.gitGrant == nil)
        try project.write(selectedPath, privateText + "\n")
        await #expect(throws: SyncProblem.missing) { try await call(monitor, SyncRequest(operation: .document, ref: ref)) }
        let fresh = try await service.capture(includeCandidates: false)
        let freshRow = try #require(fresh.rows.first(where: { $0.path == selectedPath && $0.layer == .unstaged }))
        let branchPreview = try await host.prepareGitShare(service: service, source: fresh, selection: [freshRow], includeBranch: true, with: peer)
        #expect(branchPreview.projection.branch == privateBranch)
        try await host.confirmGitShare(branchPreview.id)
        let freshReply = try await call(monitor, SyncRequest(operation: .document, ref: branchPreview.projection.ref))
        #expect(freshReply.document?.gitStatus?.branch == privateBranch)
        model.coding.close()
        #expect(host.gitGrant == nil)
        await #expect(throws: SyncProblem.missing) { try await call(monitor, SyncRequest(operation: .document, ref: branchPreview.projection.ref)) }
    }

    @Test func sourceExcerptSharesOnlyExactOwnerReviewedPhysicalLinesAndRevokesOnVersionChange() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true), project = ScratchProject()
        let model = fixture.model, host = model.workspaceHost
        defer { host.transport.stop(); project.cleanup(); fixture.cleanup() }
        let original = "let PRIVATE_SOURCE_UNSELECTED_FIRST = 1\r\nlet café = 2\rlet decomposed = \"cafe\u{301}\"\nlet PRIVATE_SOURCE_UNSELECTED_LAST = 4"
        let updated = original.replacingOccurrences(of: "café = 2", with: "café = 3")
        try project.write("Fixture.swift", original)
        await model.newSession()
        model.coding.open(project.url)
        try await wait { !model.coding.reading }
        func openSource() async throws {
            let index = try #require(model.coding.index)
            let entry = try #require(index.entries.first(where: { $0.id == "Fixture.swift" }))
            model.coding.select(entry, line: 2)
            try await wait { !model.coding.reading && model.coding.file != nil }
        }
        try await openSource()
        host.prepare()
        host.transport.start(name: "Fixture Mac", port: 0)
        let monitor = DeviceLinkClient(store: .memory()), other = DeviceLinkClient(store: .memory())
        let projected = try await pair(host.transport, monitor, access: .codingMonitor)
        let peer = try #require(host.transport.devices.first(where: { $0.id == projected.id }))
        _ = try await pair(host.transport, other, access: .read)

        let selected = try host.sourceSelection()
        #expect(selected.path == "Fixture.swift" && selected.lineCount == 4)
        #expect(throws: SyncProblem.invalid) { try host.prepareSourceShare(selected, first: 0, last: 2, with: peer) }
        let stale = try host.prepareSourceShare(selected, first: 2, last: 3, with: peer)
        await #expect(throws: SyncProblem.missing) {
            try await call(monitor, SyncRequest(operation: .document, ref: stale.projection.ref))
        }
        try project.write("Fixture.swift", updated)
        #expect(throws: SyncProblem.stale) { try host.confirmSourceShare(stale.id) }
        #expect(host.sourceGrant == nil)
        model.coding.refresh()
        try await wait { !model.coding.reading }
        try await openSource()
        let current = try host.sourceSelection()
        let preview = try host.prepareSourceShare(current, first: 2, last: 3, with: peer)
        #expect(preview.projection.lines.map(\.number) == [2, 3])
        #expect(preview.projection.lines.map(\.ending) == [.cr, .lf])
        let exact = "let café = 3\rlet decomposed = \"cafe\u{301}\"\n"
        #expect(preview.projection.exactText.utf8.elementsEqual(exact.utf8))
        try host.confirmSourceShare(preview.id)
        #expect(throws: SyncProblem.stale) { try host.confirmSourceShare(preview.id) }
        let ref = preview.projection.ref
        let catalog = try #require(try await call(monitor, SyncRequest(operation: .catalog)).catalog)
        #expect(catalog.entries.contains(where: { $0.ref == ref && $0.ref.isLiveCodingDetail }))
        #expect(!String(decoding: try SyncCodec.encode(catalog), as: UTF8.self).contains("Fixture.swift"))
        await #expect(throws: SyncProblem.missing) { try await call(other, SyncRequest(operation: .document, ref: ref)) }
        var earlier = SyncRequest(operation: .document, ref: ref)
        earlier.liveCodingShares = true; earlier.liveCodingDiagnostics = true
        earlier.liveGuidedCodingProgress = true; earlier.codingEvidenceV2 = true
        await #expect(throws: SyncProblem.missing) { try await legacyCall(monitor, earlier) }

        let document = try #require(try await call(monitor, SyncRequest(operation: .document, ref: ref)).document)
        #expect(document.actions.isEmpty && document.sourceExcerpt?.path == "Fixture.swift")
        #expect(document.sourceExcerpt?.exactText.utf8.elementsEqual(exact.utf8) == true)
        #expect(WorkspaceClient.monitorDocumentValid(document))
        let wire = String(decoding: try SyncCodec.encode(document), as: UTF8.self)
        for excluded in ["PRIVATE_SOURCE_UNSELECTED_FIRST", "PRIVATE_SOURCE_UNSELECTED_LAST", current.root.url.path] {
            #expect(!wire.contains(excluded))
        }
        await #expect(throws: SyncProblem.denied) {
            try await call(monitor, SyncRequest(operation: .perform, command: document.command(.edit, text: "unapproved")))
        }

        // The next authorized delivery must check the exact source version.
        // Changing a file and then restoring its prior bytes does not revive
        // a grant whose version mismatch has already been observed.
        try project.write("Fixture.swift", updated + "\n// changed")
        await #expect(throws: SyncProblem.missing) { try await call(monitor, SyncRequest(operation: .document, ref: ref)) }
        #expect(host.sourceGrant == nil)
        try project.write("Fixture.swift", updated)
        await #expect(throws: SyncProblem.missing) { try await call(monitor, SyncRequest(operation: .document, ref: ref)) }
        model.coding.refresh()
        try await wait { !model.coding.reading }
        try await openSource()
        let again = try host.sourceSelection()
        let expiryPreview = try host.prepareSourceShare(again, first: 2, last: 3, with: peer)
        try host.confirmSourceShare(expiryPreview.id)
        let expiry = try #require(host.sourceGrant?.expires)
        #expect(host.sharedSource(for: peer, now: expiry) == nil && host.sourceGrant == nil)
        let scopePreview = try host.prepareSourceShare(again, first: 2, last: 3, with: peer)
        try host.confirmSourceShare(scopePreview.id)
        model.coding.close()
        #expect(host.sourceGrant == nil)
        await #expect(throws: SyncProblem.missing) {
            try await call(monitor, SyncRequest(operation: .document, ref: scopePreview.projection.ref))
        }
    }

    @Test func rememberedCodingMonitorIsHostScopedAcrossLegacyRequestsAndRestartWithoutDeviceCache() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true), project = ScratchProject()
        let model = fixture.model, host = model.workspaceHost
        let cacheDirectory = fixture.directory.appendingPathComponent("coding-monitor-device")
        let phoneStore = DeviceLinkStore.memory()
        let client = WorkspaceClient(store: phoneStore, directory: cacheDirectory)
        defer { client.disconnect(); host.transport.stop(); project.cleanup(); fixture.cleanup() }
        await model.newSession()
        let chat = try #require(model.current?.id)
        let artifact = try #require(model.artifacts.create(title: "PRIVATE_MONITOR_ARTIFACT", body: "PRIVATE_MONITOR_BODY"))
        let createdProject = model.projects.create("PRIVATE_MONITOR_PROJECT")
        let projectID = try #require(createdProject)
        try project.write("Fixture.swift", "let secret = 1\n")
        model.coding.open(project.url)
        try await wait { !model.coding.reading }
        let root = try #require(model.coding.root), endpoint = try #require(model.endpoint)
        let scope = ProjectSubagentScope(root: root, endpoint: endpoint), now = Date()
        let record = ProjectSubagentRecord(id: UUID(), scope: scope, created: now, updated: now,
            title: "PRIVATE_MONITOR_TITLE", modelName: model.selectedModel,
            brief: "PRIVATE_MONITOR_BRIEF", paths: ["Fixture.swift"],
            results: [.init(role: .reviewer), .init(role: .tester)], phase: .working, issue: nil)
        try model.subagentHistory.begin(record)
        let activity = UUID()
        try model.projectActions.recordRead(activity, count: 2)
        host.prepare()
        host.transport.start(name: "Fixture Mac", port: 0, remember: true)
        try await wait("workspace listener ready", diagnostic: { "hosting=\(host.transport.hosting), issue=\(host.transport.issue ?? "none")" }) { host.transport.port != nil }
        host.transport.invite()
        let port = try #require(host.transport.port), code = try #require(host.transport.code)
        let pairing = Task {
            await client.pair(host: "127.0.0.1", port: port, code: code, name: "Fixture monitor", remember: true)
        }
        defer { pairing.cancel() }
        try await wait("workspace pair verification", diagnostic: { "hosting=\(host.transport.hosting), issue=\(host.transport.issue ?? "none"), accepted=\(host.transport.acceptedConnectionCount), hostStage=\(host.transport.handshakeStage), hostFailure=\(host.transport.handshakeFailure ?? "none"), clientStage=\(client.link.pairingStage), pending=\(host.transport.pending != nil), clientVerified=\(client.link.verification != nil), clientIssue=\(client.issue ?? "none")" }) { host.transport.pending != nil && client.link.verification != nil }
        let pending = try #require(host.transport.pending)
        #expect(pending.verification == client.link.verification && host.transport.devices.isEmpty)
        host.transport.approve(pending.id, access: .codingMonitor)
        await pairing.value
        #expect(client.connected && client.online && client.codingMonitor && !client.control)
        let projectedPeer = try #require(client.link.peer)
        let actualPeer = try #require(host.transport.devices.first(where: { $0.id == projectedPeer.id }))
        #expect(projectedPeer.access == .read && projectedPeer.scope == .codingMonitor)
        #expect(actualPeer.access == .codingMonitor && actualPeer.scope == nil)
        #expect(host.transport.isAuthorized(actualPeer))
        #expect(client.catalog.entries.allSatisfy { $0.ref.isCodingMonitorAllowed && $0.projectID == nil })
        #expect(client.catalog.models.isEmpty && client.catalog.selectedModel.isEmpty && client.catalog.actions.isEmpty)
        #expect(client.catalog.peerScope == .codingMonitor)
        let activityRef = SyncRef(area: .code, id: "activity:" + activity.uuidString)
        #expect(client.catalog.entries.contains(where: { $0.ref == activityRef }))
        let catalogWire = String(decoding: try SyncCodec.encode(client.catalog), as: UTF8.self)
        for excluded in ["PRIVATE_MONITOR_ARTIFACT", "PRIVATE_MONITOR_BODY", "PRIVATE_MONITOR_PROJECT", "PRIVATE_MONITOR_TITLE",
                         "PRIVATE_MONITOR_BRIEF", "Fixture.swift", chat, artifact.uuidString, projectID.uuidString] {
            #expect(!catalogWire.contains(excluded))
        }

        let forbidden: [SyncRef] = [
            .init(area: .chats, id: chat), .init(area: .artifacts, id: artifact.uuidString),
            .init(area: .projects, id: projectID.uuidString), .init(area: .reviews, id: "main"),
            .init(area: .scratchpad, id: "main"), .init(area: .settings, id: "main"),
            .init(area: .chip, id: "main"), .init(area: .miniChips, id: UUID().uuidString),
            .init(area: .schedules, id: UUID().uuidString), .init(area: .plugins, id: "github"),
            .init(area: .inbox, id: UUID().uuidString), .init(area: .code, id: "offer:" + UUID().uuidString)
        ]
        for ref in forbidden {
            await #expect(throws: SyncProblem.denied) { try await legacyCall(client.link, SyncRequest(operation: .document, ref: ref)) }
        }
        let search = try await legacyCall(client.link, SyncRequest(operation: .search, query: "PRIVATE_MONITOR"))
        #expect(search.matches?.isEmpty == true)
        let oldCatalog = try #require(try await legacyCall(client.link, SyncRequest(operation: .catalog)).catalog)
        #expect(oldCatalog.entries.map(\.ref) == [SyncRef(area: .code, id: "main")])
        await #expect(throws: SyncProblem.denied) {
            try await legacyCall(client.link, SyncRequest(operation: .perform, command: .init(action: .newChat)))
        }
        await #expect(throws: SyncProblem.denied) {
            try await legacyCall(client.link, SyncRequest(operation: .receipt, receipt: UUID()))
        }
        await client.open(forbidden[0])
        #expect(client.document == nil && client.issue != nil)
        client.clearIssue()

        let preview = try host.prepareReportShare(record.id, mode: .progressOnly, with: actualPeer)
        try host.confirmReportShare(preview.id)
        await client.refresh()
        let reportRef = preview.projection.ref
        #expect(client.catalog.entries.contains(where: { $0.ref == reportRef }))
        await client.open(reportRef)
        #expect(client.document?.codingReport?.phase == .working && client.document?.actions.isEmpty == true)
        #expect(client.document?.codingReport?.snapshot == nil && client.document?.codingReport?.snapshotTitle == nil)
        client.setDraft("do not save this", for: reportRef)
        #expect(client.draftReferences.isEmpty && client.pending == nil)
        client.setActive(true)
        client.setActive(false)
        #expect(client.document == nil)
        #expect(!client.catalog.entries.contains(where: { $0.ref.isLiveCodingDetail }))
        #expect(!FileManager.default.fileExists(atPath: cacheDirectory.path))
        // Simulate the exact credential shape of a prior phone that ignored
        // the optional scope marker, plus its benign static metadata cache.
        struct OldPeer: Codable {
            let id: UUID; let name: String; let access: DeviceLinkAccess
            let expires: Date; let lastSeen: Date; let generation: UUID
        }
        struct OldCredential: Codable {
            let host: String; let port: UInt16; let identity: Data; let localKey: Data
            let hostKey: Data; let name: String; let peer: OldPeer
        }
        struct CurrentCredential: Decodable {
            let peer: DeviceLinkPeer
        }
        struct OldCache: Codable {
            var version = 1
            var drafts: [String: String] = [:] // empty dictionary has same wire shape
            var pending: SyncCommand?
            var recent: [SyncEntry]
        }
        let oldCredential = try #require(try phoneStore.load(OldCredential.self, from: .client))
        try phoneStore.save(oldCredential, to: .client)
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let oldFile = cacheDirectory.appendingPathComponent(projectedPeer.id.uuidString + ".sealed")
        let oldCache = OldCache(recent: [.init(ref: .init(area: .code, id: "main"), title: "Code")])
        try client.link.protect(SyncCodec.encode(oldCache)).write(to: oldFile)
        client.disconnect()
        #expect(FileManager.default.fileExists(atPath: oldFile.path))

        host.transport.stop()
        try #require(try host.transport.restore())
        try await wait("workspace listener ready", diagnostic: { "hosting=\(host.transport.hosting), issue=\(host.transport.issue ?? "none")" }) { host.transport.port != nil }
        let restoredHostPeer = try #require(host.transport.devices.first(where: { $0.id == actualPeer.id }))
        #expect(restoredHostPeer.access == .codingMonitor && restoredHostPeer.scope == nil)
        #expect(restoredHostPeer.generation != actualPeer.generation)
        await client.restore()
        #expect(client.connected && client.online && client.codingMonitor && !client.control)
        #expect(client.catalog.entries.allSatisfy { $0.ref.isCodingMonitorAllowed })
        #expect(client.catalog.peerScope == .codingMonitor)
        #expect(try phoneStore.load(CurrentCredential.self, from: .client)?.peer.scope == .codingMonitor)
        #expect(host.reportGrant == nil)
        #expect(!client.catalog.entries.contains(where: { $0.ref == reportRef }))
        await #expect(throws: SyncProblem.denied) {
            try await legacyCall(client.link, SyncRequest(operation: .document, ref: forbidden[1]))
        }
        #expect(!FileManager.default.fileExists(atPath: oldFile.path))
        host.transport.revoke(restoredHostPeer.id)
        await client.refresh()
        #expect(!client.connected)
        #expect(!FileManager.default.fileExists(atPath: oldFile.path))
    }

    @Test func loopbackProjectionPermissionsAndDurableReceipt() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        let model = fixture.model, host = model.workspaceHost
        defer { host.transport.stop(); fixture.cleanup() }
        host.prepare()
        #expect(host.issue == nil)
        await model.newSession()
        let chat = try #require(model.current)
        let artifact = try #require(model.artifacts.create(title: "Fixture", body: "original"))
        host.transport.start(name: "Fixture Mac", port: 0)
        let reader = DeviceLinkClient(store: .memory()), controller = DeviceLinkClient(store: .memory())
        let readPeer = try await pair(host.transport, reader, access: .read)
        _ = try await pair(host.transport, controller, access: .control)
        let readerCatalog = try #require(try await call(reader, SyncRequest(operation: .catalog)).catalog)
        #expect(readerCatalog.actions.isEmpty)
        #expect(readerCatalog.entries.contains(where: { $0.ref.id == chat.id }))
        let target = SyncRef(area: .artifacts, id: artifact.uuidString)
        let readDoc = try #require(try await call(reader, SyncRequest(operation: .document, ref: target)).document)
        #expect(readDoc.actions.isEmpty)
        #expect(readDoc.blocks.first?.text == "original")
        let controlDoc = try #require(try await call(controller, SyncRequest(operation: .document, ref: target)).document)
        #expect(controlDoc.actions.contains(.edit))
        let command = SyncCommand(action: .edit, target: target, revision: controlDoc.revision, text: "new body")
        await #expect(throws: SyncProblem.denied) { try await call(reader, SyncRequest(operation: .perform, command: command)) }
        let receipt = try #require(try await call(controller, SyncRequest(operation: .perform, command: command)).receipt)
        #expect(receipt.problem == nil && receipt.target == target)
        #expect(model.artifacts.items.first?.body == "new body")
        let replay = try #require(try await call(controller, SyncRequest(operation: .perform, command: command)).receipt)
        #expect(replay == receipt)
        #expect(model.artifacts.items.first?.revisions.filter { $0.id == command.id }.count == 1)
        let queried = try #require(try await call(controller, SyncRequest(operation: .receipt, receipt: command.id)).receipt)
        #expect(queried == receipt)
        await #expect(throws: SyncProblem.uncertain) { try await call(reader, SyncRequest(operation: .receipt, receipt: command.id)) }
        let stale = SyncCommand(action: .edit, target: target, revision: controlDoc.revision, text: "stale overwrite")
        let refused = try #require(try await call(controller, SyncRequest(operation: .perform, command: stale)).receipt)
        #expect(refused.problem == .stale)
        #expect(model.artifacts.items.first?.body == "new body")
        host.transport.revoke(readPeer.id)
        await #expect(throws: DeviceLinkError.denied) { try await reader.send(SyncCodec.encode(SyncRequest(operation: .catalog))) }
        let reload = SyncLedger(directory: fixture.directory.appendingPathComponent("workspace"))
        let device = try #require(controller.peer?.id)
        #expect(try reload.receipt(command.id, device: device) == receipt)
    }

    @Test func linkedChatSendsOnceAndUsesRequestedModel() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        let model = fixture.model, host = model.workspaceHost
        defer { host.transport.stop(); fixture.cleanup() }
        await model.newSession()
        let chat = try #require(model.current)
        host.prepare()
        host.transport.start(name: "Fixture Mac", port: 0)
        let client = DeviceLinkClient(store: .memory())
        _ = try await pair(host.transport, client, access: .control)
        let target = SyncRef(area: .chats, id: chat.id)
        let doc = try #require(try await call(client, SyncRequest(operation: .document, ref: target)).document)
        #expect(doc.actions.contains(.send))
        let command = SyncCommand(action: .send, target: target, revision: doc.revision, text: "fixture message", modelID: "second")
        let first = try #require(try await call(client, SyncRequest(operation: .perform, command: command)).receipt)
        #expect(first.problem == nil)
        try await fixture.finish()
        let second = try #require(try await call(client, SyncRequest(operation: .perform, command: command)).receipt)
        #expect(second == first)
        let session = try await model.conversation(id: chat.id)
        #expect(session.messages.filter { $0.id == command.id }.count == 1)
        #expect(session.messages.last?.content == "second")
        #expect(session.model == "second")
    }

    @Test func exactClientCommandNeverMovesToANewlyFocusedItem() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        let model = fixture.model, host = model.workspaceHost
        let client = WorkspaceClient(store: .memory(), directory: fixture.directory.appendingPathComponent("drafts"))
        defer { client.disconnect(); host.transport.stop(); fixture.cleanup() }
        let first = try #require(model.artifacts.create(title: "First", body: "one"))
        let second = try #require(model.artifacts.create(title: "Second", body: "two"))
        host.prepare()
        host.transport.start(name: "Fixture Mac", port: 0)
        try await wait("workspace listener ready", diagnostic: { "hosting=\(host.transport.hosting), issue=\(host.transport.issue ?? "none")" }) { host.transport.port != nil }
        let port = try #require(host.transport.port)
        host.transport.invite()
        let code = try #require(host.transport.code)
        let pairing = Task { await client.pair(host: "127.0.0.1", port: port, code: code, name: "Fixture client", remember: false) }
        defer { pairing.cancel() }
        try await wait("workspace pair verification", diagnostic: { "hosting=\(host.transport.hosting), issue=\(host.transport.issue ?? "none"), accepted=\(host.transport.acceptedConnectionCount), hostStage=\(host.transport.handshakeStage), hostFailure=\(host.transport.handshakeFailure ?? "none"), clientStage=\(client.link.pairingStage), pending=\(host.transport.pending != nil), clientVerified=\(client.link.verification != nil), clientIssue=\(client.issue ?? "none")" }) { host.transport.pending != nil && client.link.verification != nil }
        host.transport.approve(try #require(host.transport.pending?.id), access: .control)
        await pairing.value
        #expect(client.online && client.control)
        await client.open(SyncRef(area: .artifacts, id: first.uuidString))
        let reviewed = try #require(client.document).command(.edit, text: "one edited")
        await client.open(SyncRef(area: .artifacts, id: second.uuidString))
        #expect(await client.perform(reviewed) == false)
        #expect(model.artifacts.items.first(where: { $0.id == first })?.body == "one")
        #expect(model.artifacts.items.first(where: { $0.id == second })?.body == "two")
        await client.open(SyncRef(area: .artifacts, id: first.uuidString))
        let current = try #require(client.document).command(.edit, text: "one edited")
        #expect(await client.perform(current))
        #expect(model.artifacts.items.first(where: { $0.id == first })?.body == "one edited")
    }

    @Test func rememberedOutboxRetainsExactPendingOnTerminalSealedWriteFailureAndNeverResends() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        let model = fixture.model, host = model.workspaceHost
        let drafts = fixture.directory.appendingPathComponent("terminal-outbox")
        let held = fixture.directory.appendingPathComponent("terminal-held")
        let client = WorkspaceClient(store: .memory(), directory: drafts)
        defer { client.disconnect(); host.transport.stop(); fixture.cleanup() }
        let id = try #require(model.artifacts.create(title: "Synthetic", body: "initial"))
        let target = SyncRef(area: .artifacts, id: id.uuidString)
        host.prepare()
        let handler = try #require(host.transport.handler)
        var attempts = [UUID](), receiptChecks = [UUID]()
        var blockTerminalWrite = false, loseTerminalAsBusy = false
        var replaceLocalDraft = false
        let reviewedText = "edited café\n", otherBytes = "edited cafe\u{301}\n"
        host.transport.handler = { bytes, peer in
            let request = try SyncCodec.request(bytes)
            if request.operation == .receipt, let id = request.receipt { receiptChecks.append(id) }
            if request.operation == .perform, let command = request.command {
                attempts.append(command.id)
                let reply = try await handler(bytes, peer)
                if replaceLocalDraft { replaceLocalDraft = false; client.setDraft(otherBytes, for: target) }
                if blockTerminalWrite {
                    blockTerminalWrite = false
                    try FileManager.default.moveItem(at: drafts, to: held)
                    try Data("fixture cache directory unavailable".utf8).write(to: drafts)
                }
                if loseTerminalAsBusy {
                    loseTerminalAsBusy = false
                    // A top-level problem without a dispatch proof may
                    // arrive even after a successful real host mutation.
                    return try SyncCodec.encode(SyncResponse(id: request.id, problem: .busy))
                }
                return reply
            }
            return try await handler(bytes, peer)
        }
        host.transport.start(name: "Fixture Mac", port: 0)
        try await wait { host.transport.port != nil }
        host.transport.invite()
        let port = try #require(host.transport.port), code = try #require(host.transport.code)
        let pairing = Task { await client.pair(host: "127.0.0.1", port: port, code: code, name: "Fixture control", remember: true) }
        defer { pairing.cancel() }
        try await wait { host.transport.pending != nil && client.link.verification != nil }
        host.transport.approve(try #require(host.transport.pending?.id), access: .control)
        await pairing.value
        try #require(client.online && client.control && client.link.remembered)
        await client.open(target)
        client.setDraft("prior local bytes", for: target)
        var expired = try #require(client.document).command(.edit, text: "old reviewed text")
        expired.created = Date().addingTimeInterval(-601)
        #expect(!(await client.perform(expired)))
        #expect(client.pending == nil && attempts.isEmpty)
        // NUL is not a valid action input. The real host rejects before
        // ledger entry, and current clients verify its fresh bound proof.
        let invalid = try #require(client.document).command(.edit, text: "invalid\u{0}text")
        #expect(!(await client.perform(invalid)))
        #expect(client.pending == nil && client.draft(for: target) == "prior local bytes")
        #expect(model.artifacts.items.first?.body == "initial")
        // A durable staged operation whose real successful receipt loses
        // local storage must retain that exact outbox ID, never create a
        // second operation even if its previous sealed state is unavailable.
        client.setDraft(reviewedText, for: target)
        let command = try #require(client.document).command(.edit, text: reviewedText)
        blockTerminalWrite = true; replaceLocalDraft = true
        #expect(!(await client.perform(command)))
        #expect(client.pending == command)
        #expect(client.pendingResolutionNote?.contains("confirmed the requested action") == true)
        #expect(client.issue?.contains("Do not resend") == true)
        #expect(client.draft(for: target).utf8.elementsEqual(otherBytes.utf8))
        #expect(model.artifacts.items.first?.body.utf8.elementsEqual(reviewedText.utf8) == true)
        let peerID = try #require(client.link.peer?.id.uuidString)
        let pendingFile = held.appendingPathComponent(peerID + ".sealed")
        let staged = try JSONSerialization.jsonObject(with: client.link.unprotect(Data(contentsOf: pendingFile))) as? [String: Any]
        #expect((staged?["pending"] as? [String: Any])?["id"] as? String == command.id.uuidString)
        #expect(!(await client.perform(command)))
        #expect(attempts == [invalid.id, command.id])
        // Restore the exact held sealed file, then ask only for the retained
        // operation receipt. Canonically equal but byte-different local edits
        // remain a draft rather than being erased by the original ack.
        try FileManager.default.removeItem(at: drafts)
        try FileManager.default.moveItem(at: held, to: drafts)
        await client.reconcile()
        #expect(client.pending == nil && client.pendingResolutionNote == nil)
        #expect(client.draft(for: target).utf8.elementsEqual(otherBytes.utf8))
        #expect(model.artifacts.items.first?.revisions.filter { $0.id == command.id }.count == 1)
        #expect(receiptChecks == [command.id])
        // The artifact revision changed. Reopen/review a distinct exact
        // current operation; simulate a legacy top-level busy response
        // after the actual host mutation. It is not a terminal proof.
        await client.open(target)
        client.discardDraft(for: target)
        client.setDraft("next reviewed edit", for: target)
        let next = try #require(client.document).command(.edit, text: "next reviewed edit")
        loseTerminalAsBusy = true
        #expect(!(await client.perform(next)))
        #expect(client.pending == next)
        #expect(client.hasDraft(for: target))
        #expect(model.artifacts.items.first?.body == "next reviewed edit")
        await client.reconcile()
        #expect(client.pending == nil && !client.hasDraft(for: target))
        #expect(attempts == [invalid.id, command.id, next.id])
        #expect(receiptChecks == [command.id, next.id])
        #expect(model.artifacts.items.first?.revisions.filter { $0.id == next.id }.count == 1)
        client.disconnect(); await client.restore()
        #expect(client.connected && client.online && client.pending == nil)
        #expect(attempts == [invalid.id, command.id, next.id])
    }

    @Test func authenticatedRevocationClearsPrivateMemoryEvenWhenSavedCredentialRemovalFails() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        let model = fixture.model, host = model.workspaceHost
        var refuseRemoval = false
        let store = DeviceLinkStore.memory(rejectRemoval: { refuseRemoval })
        let drafts = fixture.directory.appendingPathComponent("revoke-cache")
        let client = WorkspaceClient(store: store, directory: drafts)
        defer { refuseRemoval = false; client.disconnect(); host.transport.stop(); fixture.cleanup() }
        let id = try #require(model.artifacts.create(title: "Synthetic", body: "PRIVATE_SYNTHETIC_REVOKE_BODY"))
        let target = SyncRef(area: .artifacts, id: id.uuidString)
        host.prepare(); host.transport.start(name: "Fixture Mac", port: 0)
        try await wait { host.transport.port != nil }
        host.transport.invite()
        let port = try #require(host.transport.port), code = try #require(host.transport.code)
        let pairing = Task { await client.pair(host: "127.0.0.1", port: port, code: code, name: "Fixture", remember: true) }
        defer { pairing.cancel() }
        try await wait { host.transport.pending != nil && client.link.verification != nil }
        host.transport.approve(try #require(host.transport.pending?.id), access: .control)
        await pairing.value
        try #require(client.connected && client.online && client.control)
        await client.open(target)
        client.setDraft("PRIVATE_SYNTHETIC_DRAFT", for: target)
        // Exact durable prior state, not a composer debounce.
        client.disconnect(); try #require(!client.connected)
        await client.restore(); await client.open(target)
        let peerID = try #require(client.link.peer?.id)
        let sealed = drafts.appendingPathComponent(peerID.uuidString + ".sealed")
        try #require(FileManager.default.fileExists(atPath: sealed.path))
        #expect(client.document?.blocks.contains { $0.text.contains("PRIVATE_SYNTHETIC_REVOKE_BODY") } == true)
        #expect(client.hasDraft(for: target))
        #expect(client.recentViewCount > 0)
        let unrelated = drafts.appendingPathComponent(UUID().uuidString + ".sealed")
        try Data("unrelated fixture cache".utf8).write(to: unrelated)
        refuseRemoval = true
        host.transport.revoke(peerID)
        await client.refresh()
        #expect(!client.connected && !client.online && !client.control)
        #expect(client.document == nil && client.catalog.entries.isEmpty && client.matches.isEmpty)
        #expect(client.draftReferences.isEmpty && client.recentViewCount == 0 && client.pending == nil)
        let receipt = try #require(client.lastForgetReceipt)
        #expect(receipt.remote == .accessEnded && receipt.credential == .unconfirmed && receipt.cache == .removed)
        #expect(client.issue?.contains("could not be confirmed") == true)
        #expect(!FileManager.default.fileExists(atPath: sealed.path))
        #expect(try Data(contentsOf: unrelated) == Data("unrelated fixture cache".utf8))
        // No accidental restore of a known retired credential while key
        // removal is uncertain. Explicit disconnected forget is local only.
        await client.restore()
        #expect(!client.connected && client.document == nil && client.draftReferences.isEmpty)
        refuseRemoval = false
        let receivedBefore = host.transport.acceptedConnectionCount
        client.forgetDisconnectedSaved()
        let retried = try #require(client.lastForgetReceipt)
        #expect(retried.remote == .notContacted && retried.credential == .confirmedRemoved && retried.cache == .absent)
        #expect(host.transport.acceptedConnectionCount == receivedBefore)
        #expect(try client.link.savedPeerForCleanup() == nil)
        #expect(!client.connected && FileManager.default.fileExists(atPath: unrelated.path))
    }

    @Test func localExpiryClearsPrivateProjectionAndCacheWithoutHostContactEvenWhenKeyRemovalFails() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        let model = fixture.model, host = model.workspaceHost
        var instant = Date(), refuseRemoval = false
        let store = DeviceLinkStore.memory(rejectRemoval: { refuseRemoval })
        let drafts = fixture.directory.appendingPathComponent("expiry-cache")
        let client = WorkspaceClient(store: store, directory: drafts, now: { instant })
        defer { refuseRemoval = false; client.disconnect(); host.transport.stop(); fixture.cleanup() }
        let artifact = try #require(model.artifacts.create(title: "Synthetic expiry", body: "PRIVATE_EXPIRY_FIXTURE"))
        let target = SyncRef(area: .artifacts, id: artifact.uuidString)
        host.prepare(); host.transport.start(name: "Fixture Mac", port: 0)
        try await wait { host.transport.port != nil }
        host.transport.invite()
        let port = try #require(host.transport.port), code = try #require(host.transport.code)
        let pairing = Task { await client.pair(host: "127.0.0.1", port: port, code: code, name: "Fixture", remember: true) }
        defer { pairing.cancel() }
        try await wait { host.transport.pending != nil && client.link.verification != nil }
        host.transport.approve(try #require(host.transport.pending?.id), access: .control)
        await pairing.value
        try #require(client.connected && client.control)
        await client.open(target)
        client.setDraft("PRIVATE_EXPIRY_DRAFT", for: target)
        // Actual durable remembered state, not a pending debounce.
        client.disconnect(); await client.restore(); await client.open(target)
        try #require(client.connected && client.document != nil && client.hasDraft(for: target))
        let peer = try #require(client.link.peer)
        let file = drafts.appendingPathComponent(peer.id.uuidString + ".sealed")
        try #require(FileManager.default.fileExists(atPath: file.path))
        let before = host.transport.acceptedConnectionCount
        refuseRemoval = true
        instant = peer.expires.addingTimeInterval(1)
        #expect(!client.control)
        client.setActive(true) // Foreground local check; no host request.
        #expect(!client.connected && !client.online && client.document == nil)
        #expect(client.catalog.entries.isEmpty && client.draftReferences.isEmpty && client.recentViewCount == 0 && client.pending == nil)
        let receipt = try #require(client.lastForgetReceipt)
        #expect(receipt.remote == .accessEnded && receipt.credential == .unconfirmed && receipt.cache == .removed)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(host.transport.acceptedConnectionCount == before)
        #expect(host.transport.devices.contains { $0.id == peer.id }) // No claim of host list removal.
        refuseRemoval = false
        client.forgetDisconnectedSaved()
        #expect(try client.link.savedPeerForCleanup() == nil)
        #expect(host.transport.acceptedConnectionCount == before)
    }

    @Test func explicitForgetSeparatesConfirmedRemoteRevocationFromUnsafeLocalCache() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        let model = fixture.model, host = model.workspaceHost
        let drafts = fixture.directory.appendingPathComponent("forget-cache")
        let client = WorkspaceClient(store: .memory(), directory: drafts)
        defer { client.disconnect(); host.transport.stop(); fixture.cleanup() }
        host.prepare(); host.transport.start(name: "Fixture Mac", port: 0)
        try await wait { host.transport.port != nil }
        host.transport.invite()
        let port = try #require(host.transport.port), code = try #require(host.transport.code)
        let pairing = Task { await client.pair(host: "127.0.0.1", port: port, code: code, name: "Fixture", remember: true) }
        defer { pairing.cancel() }
        try await wait { host.transport.pending != nil && client.link.verification != nil }
        host.transport.approve(try #require(host.transport.pending?.id), access: .control)
        await pairing.value
        try #require(client.connected && client.control)
        client.disconnect(); try #require(!client.connected); await client.restore()
        let peerID = try #require(client.link.peer?.id)
        let destination = drafts.appendingPathComponent(peerID.uuidString + ".sealed")
        let external = fixture.directory.appendingPathComponent("unrelated-local")
        try Data("outside sentinel".utf8).write(to: external)
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
        try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: external)
        await client.forget()
        let receipt = try #require(client.lastForgetReceipt)
        #expect(receipt.remote == .confirmedRemoved && receipt.credential == .confirmedRemoved && receipt.cache == .unsafeRetained)
        #expect(!client.connected && !host.transport.devices.contains { $0.id == peerID })
        #expect(client.document == nil && client.catalog.entries.isEmpty)
        #expect(try Data(contentsOf: external) == Data("outside sentinel".utf8))
        #expect(try destination.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
        #expect(try client.link.savedPeerForCleanup() == nil)
        #expect(client.canRetryPreviousCacheCleanup)
        // The owner corrects the unsafe link, then explicitly retries the
        // exact already-forgotten peer cache without a saved key or host call.
        try FileManager.default.removeItem(at: destination)
        let accepts = host.transport.acceptedConnectionCount
        client.retryPreviousCacheCleanup()
        let retried = try #require(client.lastForgetReceipt)
        #expect(retried.remote == .confirmedRemoved && retried.credential == .confirmedRemoved && retried.cache == .absent)
        #expect(!client.canRetryPreviousCacheCleanup && host.transport.acceptedConnectionCount == accepts)
        #expect(try Data(contentsOf: external) == Data("outside sentinel".utf8))
    }

    @Test func concurrentRememberedClientsCannotOverwriteOrReplayTheSameEncryptedOutbox() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        let model = fixture.model, host = model.workspaceHost
        let store = DeviceLinkStore.memory(), drafts = fixture.directory.appendingPathComponent("shared-peer-outbox")
        let first = WorkspaceClient(store: store, directory: drafts)
        let second = WorkspaceClient(store: store, directory: drafts)
        defer { first.disconnect(); second.disconnect(); host.transport.stop(); fixture.cleanup() }
        let artifact = try #require(model.artifacts.create(title: "Fixture", body: "initial"))
        let target = SyncRef(area: .artifacts, id: artifact.uuidString)
        host.prepare()
        let original = try #require(host.transport.handler)
        var performed = [UUID](), receipts = [UUID]()
        host.transport.handler = { bytes, peer in
            let request = try SyncCodec.request(bytes)
            if request.operation == .perform, let command = request.command {
                performed.append(command.id)
                _ = try await original(bytes, peer)
                return try SyncCodec.encode(SyncResponse(id: request.id, problem: .uncertain))
            }
            if request.operation == .receipt, let id = request.receipt { receipts.append(id) }
            return try await original(bytes, peer)
        }
        host.transport.start(name: "Fixture Mac", port: 0)
        try await wait { host.transport.port != nil }
        host.transport.invite()
        let port = try #require(host.transport.port), code = try #require(host.transport.code)
        let pairing = Task { await first.pair(host: "127.0.0.1", port: port, code: code, name: "Synthetic peer", remember: true) }
        defer { pairing.cancel() }
        try await wait { host.transport.pending != nil && first.link.verification != nil }
        host.transport.approve(try #require(host.transport.pending?.id), access: .control)
        await pairing.value
        try #require(first.online && first.control && first.localWritesAvailable)
        await first.open(target)
        first.setDraft("reviewed real edit", for: target)
        let command = try #require(first.document).command(.edit, text: "reviewed real edit")
        #expect(!(await first.perform(command)))
        #expect(first.pending == command && first.hasDraft(for: target))
        let peerID = try #require(first.link.peer?.id)
        let sealed = drafts.appendingPathComponent(peerID.uuidString + ".sealed")
        let staged = try Data(contentsOf: sealed)
        // A separate client instance has authenticated host access but not
        // the local active writer lease. It is explicitly read-only and
        // cannot erase the authoritative encrypted pending/body state.
        await second.restore()
        #expect(second.connected && second.online)
        #expect(!second.control && !second.localWritesAvailable && second.pending == nil)
        await second.open(target)
        #expect(second.document?.ref == target)
        second.setDraft("must not overwrite first", for: target)
        #expect(!second.hasDraft(for: target))
        #expect(!(await second.perform(command)))
        #expect(try Data(contentsOf: sealed) == staged)
        #expect(performed == [command.id] && receipts.isEmpty)
        second.disconnect()
        #expect(!second.connected)
        first.disconnect()
        #expect(!first.connected)
        // Once the first exact writer releases the lease, restore the same
        // remembered peer, query only its durable original receipt, and
        // resolve without resending the action or deleting another draft.
        await second.restore()
        #expect(second.connected && second.online && second.control && second.localWritesAvailable)
        #expect(second.pending == nil && !second.hasDraft(for: target))
        #expect(performed == [command.id] && receipts == [command.id])
        #expect(model.artifacts.items.first?.revisions.filter { $0.id == command.id }.count == 1)
        #expect(model.artifacts.items.first?.body == "reviewed real edit")
    }

    @Test func fullLocalDraftBackupRemainsAvailableWithoutHostItemAndPendingBackupNeverReplays() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        let model = fixture.model, host = model.workspaceHost
        let client = WorkspaceClient(store: .memory(), directory: fixture.directory.appendingPathComponent("local-backup"))
        defer { client.disconnect(); host.transport.stop(); fixture.cleanup() }
        let artifact = try #require(model.artifacts.create(title: "Fixture", body: "initial"))
        let target = SyncRef(area: .artifacts, id: artifact.uuidString)
        host.prepare()
        let original = try #require(host.transport.handler)
        var delivered = [UUID](), queried = [UUID]()
        host.transport.handler = { bytes, peer in
            let request = try SyncCodec.request(bytes)
            if request.operation == .perform, let command = request.command {
                delivered.append(command.id)
                _ = try await original(bytes, peer)
                return try SyncCodec.encode(SyncResponse(id: request.id, problem: .uncertain))
            }
            if request.operation == .receipt, let id = request.receipt { queried.append(id) }
            return try await original(bytes, peer)
        }
        host.transport.start(name: "Fixture Mac", port: 0)
        try await wait { host.transport.port != nil }
        host.transport.invite()
        let port = try #require(host.transport.port), code = try #require(host.transport.code)
        let pairing = Task { await client.pair(host: "127.0.0.1", port: port, code: code, name: "Fixture", remember: false) }
        defer { pairing.cancel() }
        try await wait { host.transport.pending != nil && client.link.verification != nil }
        host.transport.approve(try #require(host.transport.pending?.id), access: .control)
        await pairing.value
        try #require(client.connected && client.online && client.control)
        await client.open(target)
        let firstText = "café\r\n😀"
        client.setDraft(firstText, for: target)
        let old = try #require(client.captureLocalDraftRecovery(target))
        #expect(client.localRecoveryStillCurrent(old))
        client.setDraft("cafe\u{301}\r\n😀", for: target)
        #expect(!client.localRecoveryStillCurrent(old))
        let command = try #require(client.document).command(.edit, text: client.draft(for: target))
        #expect(!(await client.perform(command)))
        let pending = try #require(client.captureLocalPendingTextRecovery())
        #expect(client.localRecoveryStillCurrent(pending))
        #expect(pending.bytes == Data(command.text.utf8))
        let held = CompanionLocalRecoveryFile(bytes: pending.bytes).exactFileWrapper()
        #expect(held.regularFileContents == pending.bytes)
        #expect(delivered == [command.id] && queried.isEmpty)
        await client.reconcile()
        #expect(!client.localRecoveryStillCurrent(pending))
        #expect(client.pending == nil && delivered == [command.id] && queried == [command.id])
        // Even after an item is removed from the host catalog and the phone
        // loses the current Mac view, its full local unsaved draft is useful.
        let raw = "\u{FEFF}" + String(repeating: "a", count: 16_382) + "😀\r\ncafe\u{301}\r" + String(repeating: "한", count: 12_000) + "\u{0}\n"
        await client.open(target)
        client.setDraft(raw, for: target)
        let draft = try #require(client.captureLocalDraftRecovery(target))
        model.artifacts.delete(artifact)
        await client.refresh()
        #expect(!client.catalog.entries.contains { $0.ref == target })
        client.setActive(true); client.setActive(false)
        #expect(!client.online && client.connected)
        #expect(client.localRecoveryStillCurrent(draft))
        #expect(draft.bytes == Data(raw.utf8))
        var joined = Data()
        for index in draft.pages.indices { joined.append(Data(try #require(draft.page(index)).utf8)) }
        #expect(joined == draft.bytes)
        #expect(delivered == [command.id] && queried == [command.id])
        client.disconnect()
        #expect(!client.localRecoveryStillCurrent(draft) && client.captureLocalDraftRecovery(target) == nil)
    }

    @Test func recoveryChecksOriginalReceiptAndNeverResendsUnconfirmedEdit() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        let model = fixture.model, host = model.workspaceHost
        let client = WorkspaceClient(store: .memory(), directory: fixture.directory.appendingPathComponent("drafts"))
        defer { client.disconnect(); host.transport.stop(); fixture.cleanup() }
        let id = try #require(model.artifacts.create(title: "Fixture", body: "original"))
        let target = SyncRef(area: .artifacts, id: id.uuidString)
        host.prepare()
        let handler = try #require(host.transport.handler)
        var attempts = [UUID]()
        var receiptChecks = [UUID]()
        host.transport.handler = { bytes, peer in
            let request = try SyncCodec.request(bytes)
            if request.operation == .perform, let command = request.command {
                attempts.append(command.id)
                _ = try await handler(bytes, peer)
                // Simulate lost acknowledgement after the actual host
                // mutation: only a receipt query can resolve the operation.
                return try SyncCodec.encode(SyncResponse(id: request.id, problem: .uncertain))
            }
            if request.operation == .receipt, let id = request.receipt { receiptChecks.append(id) }
            return try await handler(bytes, peer)
        }
        host.transport.start(name: "Fixture", port: 0)
        try await wait("workspace listener ready", diagnostic: { "hosting=\(host.transport.hosting), issue=\(host.transport.issue ?? "none")" }) { host.transport.port != nil }
        let port = try #require(host.transport.port)
        host.transport.invite()
        let code = try #require(host.transport.code)
        let pairing = Task { await client.pair(host: "127.0.0.1", port: port, code: code, name: "Fixture client", remember: false) }
        defer { pairing.cancel() }
        try await wait("workspace pair verification", diagnostic: { "hosting=\(host.transport.hosting), issue=\(host.transport.issue ?? "none"), accepted=\(host.transport.acceptedConnectionCount), hostStage=\(host.transport.handshakeStage), hostFailure=\(host.transport.handshakeFailure ?? "none"), clientStage=\(client.link.pairingStage), pending=\(host.transport.pending != nil), clientVerified=\(client.link.verification != nil), clientIssue=\(client.issue ?? "none")" }) { host.transport.pending != nil && client.link.verification != nil }
        host.transport.approve(try #require(host.transport.pending?.id), access: .control)
        await pairing.value
        #expect(client.online && client.lastHostResponse != nil)
        await client.open(target)
        client.setDraft("edited", for: target)
        #expect(client.draftReferences == [target])
        let command = try #require(client.document).command(.edit, text: "edited")
        #expect(await client.perform(command) == false)
        #expect(client.pending == command)
        #expect(client.hasDraft(for: target))
        #expect(model.artifacts.items.first?.body == "edited")
        client.dismissPending(UUID())
        #expect(client.pending == command)
        client.discardRecoveryDraft(for: target)
        #expect(client.hasDraft(for: target))
        await client.reconcile()
        #expect(client.pending == nil)
        #expect(client.draftReferences.isEmpty)
        #expect(attempts == [command.id])
        #expect(receiptChecks == [command.id])
        #expect(model.artifacts.items.first?.revisions.filter { $0.id == command.id }.count == 1)
        client.setDraft("another edit", for: target)
        let next = try #require(client.document).command(.edit, text: "another edit")
        #expect(await client.perform(next) == false)
        #expect(client.pending == next)
        client.disconnect()
        #expect(!client.connected && client.lastHostResponse == nil)
        #expect(client.issue?.contains("may already have reached the Mac") == true)
    }

    @Test func offlineOpenedCopyIsReadableButNeverWritableAndClearsOnOptOut() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        let model = fixture.model, host = model.workspaceHost
        let client = WorkspaceClient(store: .memory(), directory: fixture.directory.appendingPathComponent("drafts"))
        defer { client.disconnect(); host.transport.stop(); fixture.cleanup() }
        let id = try #require(model.artifacts.create(title: "Offline sample", body: "original body"))
        let target = SyncRef(area: .artifacts, id: id.uuidString)
        host.prepare()
        host.transport.start(name: "Fixture Mac", port: 0)
        try await wait("workspace listener ready", diagnostic: { "hosting=\(host.transport.hosting), issue=\(host.transport.issue ?? "none")" }) { host.transport.port != nil }
        host.transport.invite()
        let port = try #require(host.transport.port)
        let code = try #require(host.transport.code)
        let pairing = Task { await client.pair(host: "127.0.0.1", port: port, code: code, name: "Fixture client", remember: false) }
        defer { pairing.cancel() }
        try await wait("workspace pair verification", diagnostic: { "hosting=\(host.transport.hosting), issue=\(host.transport.issue ?? "none"), accepted=\(host.transport.acceptedConnectionCount), hostStage=\(host.transport.handshakeStage), hostFailure=\(host.transport.handshakeFailure ?? "none"), clientStage=\(client.link.pairingStage), pending=\(host.transport.pending != nil), clientVerified=\(client.link.verification != nil), clientIssue=\(client.issue ?? "none")" }) { host.transport.pending != nil && client.link.verification != nil }
        host.transport.approve(try #require(host.transport.pending?.id), access: .control)
        await pairing.value
        await client.open(target)
        #expect(client.document?.actions.contains(.edit) == true)
        #expect(client.documentCachedAt == nil && client.recentViewCount == 1)
        client.closeDocument()
        host.transport.stop()
        await client.open(target)
        #expect(!client.online && client.documentCachedAt != nil)
        #expect(client.lastConnectionDiagnostic == .unreachable && client.lastConnectionAttempt != nil)
        let safeReport = CompanionLinkDiagnosticSnapshot(client: client).report
        #expect(safeReport.contains("Mac not reachable"))
        #expect(!safeReport.contains("127.0.0.1") && !safeReport.contains("Fixture Mac"))
        #expect(!safeReport.contains(target.id) && !safeReport.contains("original body"))
        let cached = try #require(client.document)
        #expect(cached.completeEditableBody == "original body")
        #expect(cached.actions.isEmpty && cached.older == nil)
        let offlineMatch = try #require(client.searchOpenedCopies("original").first)
        #expect(offlineMatch.entry.ref == target && offlineMatch.blockID == "body")
        #expect(offlineMatch.excerpt == "original body")
        client.setDraft("offline draft", for: target)
        #expect(client.draft(for: target) == "offline draft")
        #expect(await client.perform(cached.command(.edit, text: "unsafe overwrite")) == false)
        #expect(client.pending == nil)
        #expect(model.artifacts.items.first(where: { $0.id == id })?.body == "original body")
        client.setKeepRecentViews(false)
        #expect(client.recentViewCount == 0 && client.document == nil && client.documentCachedAt == nil)
        #expect(client.searchOpenedCopies("original").isEmpty)
        #expect(client.draft(for: target) == "offline draft")
        client.disconnect()
        #expect(client.recentViewCount == 0 && client.document == nil && client.draftReferences.isEmpty)
        #expect(client.lastConnectionAttempt == nil && client.lastConnectionDiagnostic == nil)
    }

    @Test func exactOriginalBaseSurvivesRememberedRestoreAndMergedDraftRequiresSeparateSave() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        let model = fixture.model, host = model.workspaceHost
        let drafts = fixture.directory.appendingPathComponent("merge-drafts"), held = fixture.directory.appendingPathComponent("merge-held")
        let client = WorkspaceClient(store: .memory(), directory: drafts)
        defer { client.disconnect(); host.transport.stop(); fixture.cleanup() }
        let base = "alpha=1\r\nbeta=café\r\ngamma=3\n"
        let local = "alpha=1\r\nbeta=cafe\u{301}\r\ngamma=30"
        let changed = "alpha=10\r\nbeta=café\r\ngamma=3\n"
        let merged = "alpha=10\r\nbeta=cafe\u{301}\r\ngamma=30"
        let id = try #require(model.artifacts.create(title: "Fixture merge", body: base))
        let ref = SyncRef(area: .artifacts, id: id.uuidString)
        host.prepare()
        let original = try #require(host.transport.handler)
        var delivered = [UUID]()
        host.transport.handler = { bytes, peer in
            let request = try SyncCodec.request(bytes)
            if request.operation == .perform, let command = request.command { delivered.append(command.id) }
            return try await original(bytes, peer)
        }
        host.transport.start(name: "Fixture Mac", port: 0)
        try await wait { host.transport.port != nil }
        host.transport.invite()
        let port = try #require(host.transport.port), code = try #require(host.transport.code)
        let pairing = Task { await client.pair(host: "127.0.0.1", port: port, code: code, name: "Fixture", remember: true) }
        defer { pairing.cancel() }
        try await wait { host.transport.pending != nil && client.link.verification != nil }
        host.transport.approve(try #require(host.transport.pending?.id), access: .control)
        await pairing.value
        try #require(client.online && client.control)
        await client.open(ref)
        client.setDraft(local, for: ref)
        client.disconnect(); try #require(!client.connected)
        await client.restore(); await client.open(ref)
        #expect(client.draft(for: ref).utf8.elementsEqual(local.utf8))
        model.artifacts.edit(id, body: changed); model.artifacts.flush(); await client.refresh()
        #expect(client.draftConflict(for: ref))
        guard case .proposal(let stale) = client.prepareDraftMerge(for: ref) else { Issue.record("Exact original base did not survive remembered restoration"); return }
        #expect(stale.base.utf8.elementsEqual(base.utf8))
        #expect(stale.proposal.bytes == Data(merged.utf8))
        // Canonically identical but byte-different local draft change must
        // invalidate the old review; no save or host operation follows.
        client.setDraft("alpha=1\r\nbeta=café\r\ngamma=30", for: ref)
        #expect(!client.applyMergedDraft(stale))
        #expect(client.draftConflict(for: ref) && delivered.isEmpty)
        client.setDraft(local, for: ref)
        guard case .proposal(let reviewed) = client.prepareDraftMerge(for: ref) else { Issue.record("Expected fresh proposal"); return }
        // Inject a real disposable local persistence failure after the exact
        // review. The original text and base must survive in memory; the
        // host body is not touched and the lease cannot write elsewhere.
        try FileManager.default.moveItem(at: drafts, to: held)
        try Data("foreign cache location fixture".utf8).write(to: drafts)
        #expect(!client.applyMergedDraft(reviewed))
        #expect(client.draft(for: ref).utf8.elementsEqual(local.utf8))
        #expect(client.draftConflict(for: ref) && delivered.isEmpty)
        try FileManager.default.removeItem(at: drafts); try FileManager.default.moveItem(at: held, to: drafts)
        guard case .proposal(let fresh) = client.prepareDraftMerge(for: ref) else { Issue.record("Original base was lost on rollback"); return }
        #expect(fresh.base.utf8.elementsEqual(base.utf8))
        #expect(client.applyMergedDraft(fresh))
        #expect(client.draft(for: ref).utf8.elementsEqual(merged.utf8))
        #expect(!client.draftConflict(for: ref) && delivered.isEmpty)
        #expect(model.artifacts.items.first?.body.utf8.elementsEqual(changed.utf8) == true)
        client.disconnect(); await client.restore(); await client.open(ref)
        #expect(client.draft(for: ref).utf8.elementsEqual(merged.utf8))
        #expect(!client.draftConflict(for: ref) && delivered.isEmpty)
        // Only an explicit distinct normal Save sends the merged body.
        let save = try #require(client.document).command(.edit, text: merged)
        #expect(await client.perform(save))
        #expect(delivered == [save.id] && model.artifacts.items.first?.body.utf8.elementsEqual(merged.utf8) == true)
        client.setDraft("alpha=11\r\nbeta=cafe\u{301}\r\ngamma=30", for: ref)
        model.artifacts.edit(id, body: "alpha=12\r\nbeta=cafe\u{301}\r\ngamma=30"); model.artifacts.flush(); await client.refresh()
        guard case .conflict = client.prepareDraftMerge(for: ref) else { Issue.record("Overlapping change generated a proposal"); return }
        #expect(delivered == [save.id] && client.draftConflict(for: ref))
    }

    @Test func draftConflictOnlyAdoptsTheExactReviewedMacAndLocalVersions() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        let model = fixture.model, host = model.workspaceHost
        let client = WorkspaceClient(store: .memory(), directory: fixture.directory.appendingPathComponent("drafts"))
        defer { client.disconnect(); host.transport.stop(); fixture.cleanup() }
        let id = try #require(model.artifacts.create(title: "Draft sample", body: "v1"))
        let ref = SyncRef(area: .artifacts, id: id.uuidString)
        host.prepare()
        host.transport.start(name: "Fixture Mac", port: 0)
        try await wait("workspace listener ready", diagnostic: { "hosting=\(host.transport.hosting), issue=\(host.transport.issue ?? "none")" }) { host.transport.port != nil }
        host.transport.invite()
        let port = try #require(host.transport.port)
        let code = try #require(host.transport.code)
        let pairing = Task { await client.pair(host: "127.0.0.1", port: port, code: code, name: "Fixture client", remember: false) }
        defer { pairing.cancel() }
        try await wait("workspace pair verification", diagnostic: { "hosting=\(host.transport.hosting), issue=\(host.transport.issue ?? "none"), accepted=\(host.transport.acceptedConnectionCount), hostStage=\(host.transport.handshakeStage), hostFailure=\(host.transport.handshakeFailure ?? "none"), clientStage=\(client.link.pairingStage), pending=\(host.transport.pending != nil), clientVerified=\(client.link.verification != nil), clientIssue=\(client.issue ?? "none")" }) { host.transport.pending != nil && client.link.verification != nil }
        host.transport.approve(try #require(host.transport.pending?.id), access: .control)
        await pairing.value
        await client.open(ref)
        client.setDraft("local draft", for: ref)
        model.artifacts.edit(id, body: "v2")
        model.artifacts.flush()
        await client.refresh()
        let compared = try #require(client.document)
        #expect(client.draftConflict(for: ref) && compared.completeEditableBody == "v2")
        model.artifacts.edit(id, body: "v3")
        model.artifacts.flush()
        await client.refresh()
        client.adoptLatest(for: ref, reviewedRevision: compared.revision, reviewedCurrent: "v2", reviewedDraft: "local draft")
        #expect(client.draftConflict(for: ref))
        let latest = try #require(client.document)
        client.setDraft("latest local draft", for: ref)
        client.adoptLatest(for: ref, reviewedRevision: latest.revision, reviewedCurrent: "v3", reviewedDraft: "local draft")
        #expect(client.draftConflict(for: ref))
        client.setDraft("caf\u{e9}", for: ref)
        client.setDraft("cafe\u{301}", for: ref)
        #expect(client.draft(for: ref).utf8.elementsEqual("cafe\u{301}".utf8))
        client.adoptLatest(for: ref, reviewedRevision: latest.revision, reviewedCurrent: "v3", reviewedDraft: "caf\u{e9}")
        #expect(client.draftConflict(for: ref))
        client.adoptLatest(for: ref, reviewedRevision: latest.revision, reviewedCurrent: "unreviewed body", reviewedDraft: "cafe\u{301}")
        #expect(client.draftConflict(for: ref))
        client.setDraft("latest local draft", for: ref)
        client.adoptLatest(for: ref, reviewedRevision: latest.revision, reviewedCurrent: "v3", reviewedDraft: "latest local draft")
        #expect(!client.draftConflict(for: ref))
        #expect(model.artifacts.items.first(where: { $0.id == id })?.body == "v3")
        #expect(await client.perform(latest.command(.edit, text: "latest local draft")))
        #expect(model.artifacts.items.first(where: { $0.id == id })?.body == "latest local draft")
    }

    @Test func searchResultIsTaggedWithExactQueryAndClearedBeforeNewSearch() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        let model = fixture.model, host = model.workspaceHost
        let client = WorkspaceClient(store: .memory(), directory: fixture.directory.appendingPathComponent("drafts"))
        defer { client.disconnect(); host.transport.stop(); fixture.cleanup() }
        let alpha = try #require(model.artifacts.create(title: "Alpha test", body: "A"))
        let beta = try #require(model.artifacts.create(title: "Beta test", body: "B"))
        host.prepare()
        host.transport.start(name: "Fixture Mac", port: 0)
        try await wait("workspace listener ready", diagnostic: { "hosting=\(host.transport.hosting), issue=\(host.transport.issue ?? "none")" }) { host.transport.port != nil }
        host.transport.invite()
        let port = try #require(host.transport.port)
        let code = try #require(host.transport.code)
        let pairing = Task { await client.pair(host: "127.0.0.1", port: port, code: code, name: "Fixture client", remember: false) }
        defer { pairing.cancel() }
        try await wait("workspace pair verification", diagnostic: { "hosting=\(host.transport.hosting), issue=\(host.transport.issue ?? "none"), accepted=\(host.transport.acceptedConnectionCount), hostStage=\(host.transport.handshakeStage), hostFailure=\(host.transport.handshakeFailure ?? "none"), clientStage=\(client.link.pairingStage), pending=\(host.transport.pending != nil), clientVerified=\(client.link.verification != nil), clientIssue=\(client.issue ?? "none")" }) { host.transport.pending != nil && client.link.verification != nil }
        host.transport.approve(try #require(host.transport.pending?.id), access: .read)
        await pairing.value
        await client.search("Alpha")
        #expect(client.matchesQuery == "Alpha")
        #expect(client.matches.contains { $0.ref.id == alpha.uuidString })
        await client.search("Beta")
        #expect(client.matchesQuery == "Beta")
        #expect(client.matches.contains { $0.ref.id == beta.uuidString })
        #expect(!client.matches.contains { $0.ref.id == alpha.uuidString })
        let independent = try #require(await client.searchWorkspace("Alpha"))
        #expect(independent.contains { $0.ref.id == alpha.uuidString })
        #expect(client.matchesQuery == "Beta" && client.matches.contains { $0.ref.id == beta.uuidString })
        await client.search(" ")
        #expect(client.matchesQuery == nil && client.matches.isEmpty)
    }

    @Test func onlyOfferedDeviceCanApproveOneExactEdit() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        let project = ScratchProject()
        let model = fixture.model, host = model.workspaceHost
        defer { host.transport.stop(); project.cleanup(); fixture.cleanup() }
        try project.write("Example.swift", "let a = 1\n")
        await model.newSession()
        let chat = try #require(model.current?.id)
        model.coding.open(project.url)
        try await wait { !model.coding.reading }
        let root = try #require(model.coding.root)
        try model.projectActions.request(.edit(ProjectEdit(file: root.read("Example.swift"), replacement: "let a = 2\n")), root: root, session: chat)
        let pending = try #require(model.projectActions.pending)
        host.prepare()
        host.transport.start(name: "Fixture Mac", port: 0)
        let first = DeviceLinkClient(store: .memory()), second = DeviceLinkClient(store: .memory())
        let reader = DeviceLinkClient(store: .memory())
        let peer = try await pair(host.transport, first, access: .control)
        _ = try await pair(host.transport, second, access: .control)
        _ = try await pair(host.transport, reader, access: .read)
        let target = SyncRef(area: .code, id: "main")
        try host.shareEdit(pending.id, with: peer)
        let exact = SyncRef(area: .code, id: "offer:" + (try #require(host.offer)).id.uuidString)
        let ownCatalog = try #require(try await call(first, SyncRequest(operation: .catalog)).catalog)
        #expect(ownCatalog.entries.contains { $0.ref == exact && $0.flags.contains(.waiting) })
        for otherClient in [second, reader] {
            let theirCatalog = try #require(try await call(otherClient, SyncRequest(operation: .catalog)).catalog)
            #expect(!theirCatalog.entries.contains { $0.ref == exact || ($0.ref.area == .code && $0.flags.contains(.waiting)) })
            await #expect(throws: SyncProblem.missing) { try await call(otherClient, SyncRequest(operation: .document, ref: exact)) }
        }
        let exactDoc = try #require(try await call(first, SyncRequest(operation: .document, ref: exact)).document)
        #expect(exactDoc.ref == exact && exactDoc.actions.contains(.approve))
        #expect(exactDoc.blocks.contains { $0.kind == .diff && $0.text.contains("let a = 2") })
        let original = try #require(try await call(first, SyncRequest(operation: .document, ref: target)).document)
        #expect(original.actions.contains(.approve))
        let other = try #require(try await call(second, SyncRequest(operation: .document, ref: target)).document)
        #expect(!other.actions.contains(.approve) && !other.blocks.contains(where: { $0.kind == .diff }))
        let old = SyncCommand(action: .approve, target: target, revision: original.revision)
        host.withdraw()
        try host.shareEdit(pending.id, with: peer)
        let replacement = SyncRef(area: .code, id: "offer:" + (try #require(host.offer)).id.uuidString)
        #expect(replacement != exact)
        await #expect(throws: SyncProblem.missing) { try await call(first, SyncRequest(operation: .document, ref: exact)) }
        let refreshedCatalog = try #require(try await call(first, SyncRequest(operation: .catalog)).catalog)
        #expect(!refreshedCatalog.entries.contains { $0.ref == exact })
        #expect(refreshedCatalog.entries.contains { $0.ref == replacement && $0.flags.contains(.waiting) })
        let exactStale = try #require(try await call(first, SyncRequest(operation: .perform, command: exactDoc.command(.approve))).receipt)
        #expect(exactStale.problem == .missing)
        let stale = try #require(try await call(first, SyncRequest(operation: .perform, command: old)).receipt)
        #expect(stale.problem == .stale)
        #expect(try root.read("Example.swift").text == "let a = 1\n")
        let current = try #require(try await call(first, SyncRequest(operation: .document, ref: replacement)).document)
        let approve = current.command(.approve)
        let receipt = try #require(try await call(first, SyncRequest(operation: .perform, command: approve)).receipt)
        #expect(receipt.problem == nil && receipt.target == target)
        await #expect(throws: SyncProblem.missing) { try await call(first, SyncRequest(operation: .document, ref: replacement)) }
        #expect(try root.read("Example.swift").text == "let a = 2\n")
        #expect(try await call(first, SyncRequest(operation: .perform, command: approve)).receipt == receipt)
        #expect(model.projectActions.events.filter { $0.label == "Applied" }.count == 1)
    }

    @Test func linkedProjectionMarksBoundedCompletedMessagesPartialForReviewedExport() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        let model = fixture.model, host = model.workspaceHost
        defer { host.transport.stop(); fixture.cleanup() }
        await model.newSession()
        let original = try #require(model.current)
        await model.newSession()
        #expect(model.current?.id != original.id)
        let store = SessionStore(directory: fixture.directory.appendingPathComponent("sessions"))
        let durable = try await store.load(id: original.id)
        let exact = "  selected café text\nsecond line  "
        let updated = try await store.appendUserMessage(to: durable, content: exact)
        let long = String(repeating: "雪", count: 90_000)
        let completed = try await store.appendAssistantMessage(to: updated, content: long, state: .complete)
        #expect(completed.messages.count == 2)
        host.prepare()
        host.transport.start(name: "Fixture Mac", port: 0)
        let reader = DeviceLinkClient(store: .memory())
        _ = try await pair(host.transport, reader, access: .read)
        let target = SyncRef(area: .chats, id: original.id)
        let doc = try #require(try await call(reader, SyncRequest(operation: .document, ref: target)).document)
        #expect(doc.actions.isEmpty)
        let short = try #require(doc.blocks.first { $0.kind == .user })
        let clipped = try #require(doc.blocks.first { $0.kind == .assistant })
        #expect(short.text == exact && !short.flags.contains(.partial))
        #expect(clipped.flags.contains(.partial) && clipped.text.hasSuffix("[Excerpt truncated; open on Mac for full text.]"))
        let snapshot = try #require(CompanionExportSnapshot.capture(document: doc, blockID: short.id, online: true, cachedAt: nil))
        #expect(snapshot.text == exact && snapshot.kind == .message)
        #expect(!CompanionExportSnapshot.canReview(document: doc, blockID: clipped.id))
    }

    @Test func approvedEphemeralInboxOfferReturnsClientToStableCodeHistory() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        let project = ScratchProject()
        let model = fixture.model, host = model.workspaceHost
        let client = WorkspaceClient(store: .memory(), directory: fixture.directory.appendingPathComponent("drafts"))
        defer { client.disconnect(); host.transport.stop(); project.cleanup(); fixture.cleanup() }
        try project.write("Example.swift", "let a = 1\n")
        await model.newSession()
        let chat = try #require(model.current?.id)
        model.coding.open(project.url)
        try await wait { !model.coding.reading }
        let root = try #require(model.coding.root)
        try model.projectActions.request(.edit(ProjectEdit(file: root.read("Example.swift"), replacement: "let a = 2\n")), root: root, session: chat)
        let request = try #require(model.projectActions.pending)
        host.prepare()
        host.transport.start(name: "Fixture Mac", port: 0)
        try await wait("workspace listener ready", diagnostic: { "hosting=\(host.transport.hosting), issue=\(host.transport.issue ?? "none")" }) { host.transport.port != nil }
        host.transport.invite()
        let port = try #require(host.transport.port)
        let code = try #require(host.transport.code)
        let pairing = Task { await client.pair(host: "127.0.0.1", port: port, code: code, name: "Fixture client", remember: false) }
        defer { pairing.cancel() }
        try await wait("workspace pair verification", diagnostic: { "hosting=\(host.transport.hosting), issue=\(host.transport.issue ?? "none"), accepted=\(host.transport.acceptedConnectionCount), hostStage=\(host.transport.handshakeStage), hostFailure=\(host.transport.handshakeFailure ?? "none"), clientStage=\(client.link.pairingStage), pending=\(host.transport.pending != nil), clientVerified=\(client.link.verification != nil), clientIssue=\(client.issue ?? "none")" }) { host.transport.pending != nil && client.link.verification != nil }
        host.transport.approve(try #require(host.transport.pending?.id), access: .control)
        await pairing.value
        try host.shareEdit(request.id, with: try #require(client.link.peer))
        await client.refresh()
        let offer = try #require(client.catalog.entries.first { $0.ref.area == .code && $0.flags.contains(.waiting) }?.ref)
        let navigation = CompanionNavigation()
        navigation.open(offer)
        await client.open(offer)
        let doc = try #require(client.document)
        #expect(doc.ref == offer && doc.command(.approve).matches(doc, catalog: client.catalog))
        #expect(await navigation.submit(doc.command(.approve), using: client))
        let codeHistory = SyncRef(area: .code, id: "main")
        #expect(client.document?.ref == codeHistory && navigation.path.last?.target == codeHistory)
        #expect(client.pending == nil && client.issue == nil)
        #expect(!client.catalog.entries.contains { $0.ref == offer })
        #expect(try root.read("Example.swift").text == "let a = 2\n")
        #expect(model.projectActions.events.filter { $0.label == "Applied" }.count == 1)
    }

    @Test func codingReceiptProjectionIsRedactedAndDoesNotInferUnrecordedSuccess() throws {
        let active = UUID(), stale = UUID(), legacy = UUID(), noTests = UUID(), read = UUID()
        let evidence = SyncCodingCheckEvidence(runner: .python, actualExit: 0, observation: .noTests, observedCount: nil)
        let events: [ProjectActions.Event] = [
            .init(requestID: active, label: "Started", detail: "secret-command /Users/private/project"),
            .init(requestID: stale, label: "Started", detail: "stale-command"),
            .init(requestID: legacy, label: "Finished", detail: "Exit 0 · forged success statement"),
            .init(requestID: noTests, label: "Needs attention", detail: "private-test-output", checkEvidence: evidence),
            .init(requestID: read, label: "unexpected-model-generated-label", detail: "secret-content"),
            .init(requestID: active, label: "Review requested", detail: "private-review")
        ]
        let receipts = SyncContext.projectCodingActivity(events, pending: nil, checking: active)
        #expect(receipts.map(\.requestID) == [active, stale, legacy, noTests, read])
        #expect(receipts.map(\.displayState) == [.running, .unknown, .finishedUnknown, .noTests, .unknown])
        #expect(receipts.first?.events.map(\.kind) == [.reviewRequested, .started])
        let anyConfirmedPass = receipts.contains { $0.supportsTestPass }
        #expect(!anyConfirmedPass)
        #expect(receipts[3].check?.actualExit == 0)
        #expect(receipts[3].entry.title.contains("no matching tests"))
        let wire = String(decoding: try SyncCodec.encode(receipts), as: UTF8.self)
        for secret in ["/Users/private/project", "secret-command", "stale-command", "forged success", "private-test-output", "unexpected-model-generated-label", "secret-content", "private-review"] {
            #expect(!wire.contains(secret))
        }
        let mismatch = ProjectActions.Event(requestID: noTests, label: "Finished", detail: "", checkEvidence: evidence)
        let refused = SyncContext.projectCodingActivity([mismatch], pending: nil, checking: nil)
        #expect(refused.first?.state == .unknown && refused.first?.check == nil)
        let changedEvidence = SyncCodingCheckEvidence(runner: .swift, actualExit: 0, observation: .unconfirmed,
            observedCount: nil, reviewedSourceChanged: true)
        let changed = ProjectActions.Event(requestID: UUID(), label: "Needs attention", detail: "private", checkEvidence: changedEvidence)
        let observedChanged = SyncContext.projectCodingActivity([changed], pending: nil, checking: nil)
        #expect(observedChanged.first?.check == changedEvidence)
        #expect(observedChanged.first?.displayState == .checkUnconfirmed && observedChanged.first?.supportsTestPass == false)
        let forgedChanged = ProjectActions.Event(requestID: UUID(), label: "Finished", detail: "private", checkEvidence: changedEvidence)
        #expect(SyncContext.projectCodingActivity([forgedChanged], pending: nil, checking: nil).first?.state == .unknown)
        var duplicate = events; duplicate.append(events[0])
        #expect(SyncContext.projectCodingActivity(duplicate, pending: nil, checking: nil).isEmpty)
    }

    @Test func redactedReceiptFollowUpPreparesOnlyLocalExactDraftAndNeverSends() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true), project = ScratchProject()
        let model = fixture.model, host = model.workspaceHost
        let phoneStore = DeviceLinkStore.memory()
        let client = WorkspaceClient(store: phoneStore, directory: fixture.directory.appendingPathComponent("followup-local"))
        defer { client.disconnect(); host.transport.stop(); project.cleanup(); fixture.cleanup() }
        try project.write("requirements.txt", "# dependency-free synthetic fixture\n")
        try project.write("test_fixture.py", """
            import unittest
            class Fixture(unittest.TestCase):
                def test_followup(self):
                    print("PRIVATE_FOLLOWUP_OUTPUT")
                    self.fail("synthetic failure")
            """)
        await model.newSession()
        let session = try #require(model.current?.id)
        model.coding.open(project.url)
        try await wait { !model.coding.reading }
        let root = try #require(model.coding.root)
        let command = try #require(ProjectCheck.python.process(in: root))
        try model.projectActions.request(.check(command), root: root, session: session)
        let request = try #require(model.projectActions.pending?.id)
        #expect(await model.projectActions.approve(request, model: model))
        for _ in 0..<500 where model.projectActions.busy { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!model.projectActions.busy)
        #expect(model.projectActions.output.contains("PRIVATE_FOLLOWUP_OUTPUT"))
        host.prepare()
        host.transport.start(name: "Fixture Mac", port: 0)
        try await wait { host.transport.port != nil }
        host.transport.invite()
        let port = try #require(host.transport.port), code = try #require(host.transport.code)
        let pairing = Task {
            await client.pair(host: "127.0.0.1", port: port, code: code, name: "Fixture control", remember: true)
        }
        defer { pairing.cancel() }
        try await wait { host.transport.pending != nil && client.link.verification != nil }
        let pending = try #require(host.transport.pending)
        host.transport.approve(pending.id, access: .control)
        await pairing.value
        #expect(client.connected && client.online && client.control && !client.codingMonitor)
        let chatRef = SyncRef(area: .chats, id: session)
        let target = try #require(client.catalog.entries.first(where: { $0.ref == chatRef }))
        client.setDraft("Existing café\n", for: chatRef)
        let receiptRef = SyncRef(area: .code, id: "activity:" + request.uuidString)
        await client.open(receiptRef)
        let origin = try #require(CompanionCodingFollowUpOrigin.capture(document: client.document, online: client.online, control: client.control))
        #expect(origin.receipt.displayState == .failed && origin.redactedSummary.contains("Actual process exit:"))
        let first = try #require(CompanionCodingFollowUpReview.prepare(origin, target: target,
            question: "Investigate the next safe verification step.", existingDraft: client.draft(for: chatRef)))
        client.setDraft("Existing cafe\u{301}\n", for: chatRef)
        #expect(!first.matches(document: client.document, catalog: client.catalog, currentDraft: client.draft(for: chatRef),
                              online: client.online, control: client.control, pending: client.pending != nil))
        #expect(!client.applyCodingFollowUp(first))
        #expect(client.draft(for: chatRef).utf8.elementsEqual("Existing cafe\u{301}\n".utf8))
        // Explicitly seal and reload the exact prior draft before moving
        // its disposable cache directory. A debounce is not a persistence
        // receipt and may not have created the directory yet.
        client.disconnect()
        try #require(!client.connected)
        await client.restore()
        try #require(client.connected && client.online && client.control)
        await client.open(receiptRef)
        #expect(client.draft(for: chatRef).utf8.elementsEqual("Existing cafe\u{301}\n".utf8))
        try #require(origin.available(document: client.document, online: client.online, control: client.control))
        let review = try #require(CompanionCodingFollowUpReview.prepare(origin, target: target,
            question: "Investigate the next safe verification step.", existingDraft: client.draft(for: chatRef)))
        #expect(review.matches(document: client.document, catalog: client.catalog, currentDraft: client.draft(for: chatRef),
                               online: client.online, control: client.control, pending: client.pending != nil))
        let messagesBefore = model.current?.messages.count
        let eventsBefore = model.projectActions.events.count
        // An explicitly applied remembered handoff must not claim durable
        // success after a local storage failure. Only this disposable sealed
        // cache folder is temporarily moved aside; existing text remains.
        let directory = fixture.directory.appendingPathComponent("followup-local")
        let held = fixture.directory.appendingPathComponent("followup-held")
        try FileManager.default.moveItem(at: directory, to: held)
        try Data("synthetic unwritable cache location".utf8).write(to: directory)
        #expect(!client.applyCodingFollowUp(review))
        #expect(client.draft(for: chatRef).utf8.elementsEqual(review.previousDraft.utf8))
        #expect(client.issue?.contains("prior draft was restored in memory") == true)
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.moveItem(at: held, to: directory)
        let sealed = directory.appendingPathComponent(try #require(client.link.peer?.id.uuidString) + ".sealed")
        let initialSealed = try? Data(contentsOf: sealed)
        #expect(client.applyCodingFollowUp(review))
        // Actual sealed bytes changed before any debounce/disconnect can run.
        let persisted = try Data(contentsOf: sealed)
        #expect(persisted != initialSealed)
        #expect(client.draft(for: chatRef).utf8.elementsEqual(review.combined.utf8))
        for excluded in ["PRIVATE_FOLLOWUP_OUTPUT", root.url.path, command.commandLine, request.uuidString, receiptRef.id] {
            #expect(!client.draft(for: chatRef).contains(excluded))
        }
        await client.open(chatRef)
        #expect(client.document?.ref == chatRef && client.pending == nil)
        #expect(model.current?.messages.count == messagesBefore && !model.isGenerating)
        #expect(model.projectActions.events.count == eventsBefore)
        // Remembered full-control draft persists locally and is recovered
        // without replaying any send, unlike the coding monitor scope.
        client.disconnect()
        await client.restore()
        #expect(client.connected && client.control && client.pending == nil)
        #expect(client.draft(for: chatRef).utf8.elementsEqual(review.combined.utf8))
        #expect(model.current?.messages.count == messagesBefore && !model.isGenerating)
    }

    @Test func linkedCodingReceiptTracksActualProcessEvidenceAndPersistsWithoutCommands() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true), project = ScratchProject()
        let model = fixture.model, host = model.workspaceHost
        defer { host.transport.stop(); project.cleanup(); fixture.cleanup() }
        try project.write("requirements.txt", "# dependency-free synthetic fixture\n")
        try project.write("test_fixture.py", "import unittest\nclass Fixture(unittest.TestCase):\n    def test_one(self):\n        print('PRIVATE_SYNTHETIC_OUTPUT')\n        self.assertEqual(2+2,4)\n")
        await model.newSession()
        model.coding.open(project.url)
        try await wait { !model.coding.reading }
        let root = try #require(model.coding.root)
        let session = try #require(model.current?.id)
        let command = try #require(ProjectCheck.python.process(in: root))
        try model.projectActions.request(.check(command), root: root, session: session)
        let request = try #require(model.projectActions.pending?.id)
        let ref = SyncRef(area: .code, id: "activity:" + request.uuidString)
        host.prepare()
        host.transport.start(name: "Fixture Mac", port: 0)
        let reader = DeviceLinkClient(store: .memory()), controller = DeviceLinkClient(store: .memory())
        _ = try await pair(host.transport, reader, access: .read)
        _ = try await pair(host.transport, controller, access: .control)
        let catalog = try #require(try await call(reader, SyncRequest(operation: .catalog)).catalog)
        #expect(catalog.entries.contains { $0.ref == ref && $0.flags.contains(.locked) && !$0.flags.contains(.waiting) })
        let before = try #require(try await call(controller, SyncRequest(operation: .document, ref: ref)).document)
        #expect(before.codingReceipt?.displayState == .awaitingMacReview)
        #expect(before.actions.isEmpty && before.blocks.allSatisfy { $0.kind != .approval && $0.kind != .diff })
        let forged = before.command(.approve)
        let denied = try #require(try await call(controller, SyncRequest(operation: .perform, command: forged)).receipt)
        #expect(denied.problem == .denied)
        #expect(model.projectActions.pending?.id == request)
        #expect(await model.projectActions.approve(request, model: model))
        for _ in 0..<500 where model.projectActions.busy { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!model.projectActions.busy)
        #expect(model.projectActions.output.contains("PRIVATE_SYNTHETIC_OUTPUT"))
        let result = try #require(try await call(reader, SyncRequest(operation: .document, ref: ref)).document)
        let receipt = try #require(result.codingReceipt)
        #expect(receipt.displayState == .observedTestsPassed && receipt.supportsTestPass)
        #expect(receipt.check == .init(runner: .python, actualExit: 0, observation: .testsObserved, observedCount: 1))
        #expect(result.revision != before.revision && result.actions.isEmpty)
        let unchanged = try await call(reader, SyncRequest(operation: .document, ref: ref, since: result.revision))
        #expect(unchanged.unchanged)
        let wire = String(decoding: try SyncCodec.encode(result), as: UTF8.self)
        #expect(!wire.contains("PRIVATE_SYNTHETIC_OUTPUT") && !wire.contains(command.commandLine) && !wire.contains(root.url.path))
        let disk = WorkspaceArchive(directory: fixture.directory.appendingPathComponent("workspace"), filename: "activity.json")
        let persisted = try #require(try disk.load([ProjectActions.Event].self))
        let restored = SyncContext.projectCodingActivity(persisted, pending: nil, checking: nil)
        #expect(restored.first(where: { $0.requestID == request })?.check == receipt.check)
        // A genuinely empty test suite exits zero, but may not be projected
        // as verification. Older successful receipt remains exact and unchanged.
        try await wait("settled post-check project before new empty-suite review") { !model.coding.reading }
        try project.write("test_fixture.py", "# no discovered tests\n")
        try model.projectActions.request(.check(command), root: root, session: session)
        let noTestsID = try #require(model.projectActions.pending?.id)
        #expect(await model.projectActions.approve(noTestsID, model: model))
        for _ in 0..<500 where model.projectActions.busy { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!model.projectActions.busy)
        let noTests = try #require(try await call(reader, SyncRequest(operation: .document,
            ref: SyncRef(area: .code, id: "activity:" + noTestsID.uuidString))).document)
        #expect(noTests.codingReceipt?.check == .init(runner: .python, actualExit: 0, observation: .noTests, observedCount: nil))
        #expect(noTests.codingReceipt?.displayState == .noTests && noTests.codingReceipt?.supportsTestPass == false)
        #expect(try await call(reader, SyncRequest(operation: .document, ref: ref, since: result.revision)).unchanged)
    }

    @Test func sharedGuidedCheckpointTracksActualLocalFailRepairPassWithoutSetupOrRequestIDs() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true), project = ScratchProject()
        let model = fixture.model, host = model.workspaceHost
        defer { host.transport.stop(); project.cleanup(); fixture.cleanup() }
        try project.write("requirements.txt", "# dependency-free synthetic fixture\n")
        try project.write("main.py", "answer = 1\n")
        try project.write("test_fixture.py", """
            import unittest
            from main import answer
            class Fixture(unittest.TestCase):
                def test_answer(self):
                    print("PRIVATE_GUIDED_RAW_OUTPUT")
                    self.assertEqual(answer, 2)
            """)
        await model.newSession()
        model.coding.open(project.url)
        try await wait { !model.coding.reading }
        let root = try #require(model.coding.root)
        let index = try #require(model.coding.index)
        let session = try #require(model.current?.id)
        let draft = try CodingWorkflowDraft(goal: "PRIVATE_GUIDED_GOAL: repair synthetic answer", names: ["main.py"], index: index,
                                             runner: .python, filter: "test_answer")
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_answer", bindPrimaryChecks: true)
        try model.workflowRecovery.begin(record)
        host.prepare()
        host.transport.start(name: "Synthetic checkpoint Mac", port: 0)
        let reader = DeviceLinkClient(store: .memory()), other = DeviceLinkClient(store: .memory())
        let peer = try await pair(host.transport, reader, access: .control)
        _ = try await pair(host.transport, other, access: .read)
        let preview = try host.prepareGuidedShare(record.id, with: peer)
        let ref = preview.projection.ref
        #expect(preview.projection.events.count == 1 && preview.projection.events.first?.step == .prepared)
        await #expect(throws: SyncProblem.missing) { try await call(reader, SyncRequest(operation: .document, ref: ref)) }
        try host.confirmGuidedShare(preview.id)
        #expect(throws: SyncProblem.stale) { try host.confirmGuidedShare(preview.id) }
        let catalog = try #require(try await call(reader, SyncRequest(operation: .catalog)).catalog)
        #expect(catalog.entries.contains(where: { $0.ref == ref }))
        let hidden = try #require(try await call(other, SyncRequest(operation: .catalog)).catalog)
        #expect(!hidden.entries.contains(where: { $0.ref == ref }))
        await #expect(throws: SyncProblem.missing) { try await call(other, SyncRequest(operation: .document, ref: ref)) }
        // A prior live diagnostics client still needs the new progress opt-in.
        var prior = SyncRequest(operation: .document, ref: ref)
        prior.liveCodingShares = true; prior.liveCodingDiagnostics = true
        let oldReply = try await reader.send(SyncCodec.encode(prior))
        #expect(throws: SyncProblem.missing) { try SyncCodec.response(oldReply, for: prior) }

        let first = try #require(try await call(reader, SyncRequest(operation: .document, ref: ref)).document)
        #expect(first.actions.isEmpty && first.guidedProgress?.phase == .active)
        #expect(first.guidedProgress?.events.first?.actualExit == nil)
        try model.projectActions.request(.check(draft.command), root: root, session: session)
        let baseline = try #require(model.projectActions.pending?.id)
        try model.workflowRecovery.checkpoint(record.id, root: root, step: .baselineStarted, requestID: baseline)
        let dispatch = try #require(try await call(reader, SyncRequest(operation: .document, ref: ref)).document)
        #expect(dispatch.guidedProgress?.events.last?.step == .baselineStarted)
        #expect(dispatch.guidedProgress?.events.last?.actualExit == nil)
        #expect(await model.projectActions.approve(baseline, model: model))
        for _ in 0..<500 where model.projectActions.busy { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!model.projectActions.busy)
        let baselineReceipt = try #require(CodingWorkflowEvidence.capture(request: baseline, command: draft.command,
            events: model.projectActions.events, status: model.projectActions.status, output: model.projectActions.output,
            observation: model.projectActions.lastTestObservation, runner: .python))
        #expect(baselineReceipt.status != 0 && baselineReceipt.execution == .positive(1))
        try model.workflowRecovery.checkpoint(record.id, root: root, step: .baselineObserved,
            status: baselineReceipt.status, execution: baselineReceipt.execution, requestID: baseline)
        let failed = try #require(try await call(reader, SyncRequest(operation: .document, ref: ref)).document)
        #expect(failed.revision != dispatch.revision)
        #expect(failed.guidedProgress?.events.last?.actualExit == baselineReceipt.status)
        #expect(failed.guidedProgress?.events.last?.observedCount == 1)

        try await wait("settled baseline refresh before fresh edit review") { !model.coding.reading }
        let edit = try #require(draft.edits(["main.py": "answer = 2\n"]).first)
        try model.workflowRecovery.checkpoint(record.id, root: root, step: .editStarted)
        try model.projectActions.request(.edit(edit), root: root, session: session)
        let editID = try #require(model.projectActions.pending?.id)
        #expect(await model.projectActions.approve(editID, model: model))
        let written = try root.read("main.py")
        try model.workflowRecovery.checkpoint(record.id, root: root, step: .editObserved, sources: [written])

        try await wait("settled edit refresh before fresh verification review") { !model.coding.reading }
        try model.projectActions.request(.check(draft.command), root: root, session: session)
        let verification = try #require(model.projectActions.pending?.id)
        try model.workflowRecovery.checkpoint(record.id, root: root, step: .verificationStarted, requestID: verification)
        #expect(await model.projectActions.approve(verification, model: model))
        for _ in 0..<500 where model.projectActions.busy { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!model.projectActions.busy)
        let verificationReceipt = try #require(CodingWorkflowEvidence.capture(request: verification, command: draft.command,
            events: model.projectActions.events, status: model.projectActions.status, output: model.projectActions.output,
            observation: model.projectActions.lastTestObservation, runner: .python))
        #expect(verificationReceipt.status == 0 && verificationReceipt.execution == .positive(1))
        try model.workflowRecovery.checkpoint(record.id, root: root, step: .verificationObserved,
            status: verificationReceipt.status, execution: verificationReceipt.execution, requestID: verification)
        try model.workflowRecovery.close(record.id, root: root, completed: true)
        let complete = try #require(try await call(reader, SyncRequest(operation: .document, ref: ref)).document)
        #expect(complete.actions.isEmpty && complete.guidedProgress?.phase == .completed)
        #expect(complete.guidedProgress?.events.last?.actualExit == 0)
        #expect(complete.guidedProgress?.events.last?.observedCount == 1)
        let wire = String(decoding: try SyncCodec.encode(complete), as: UTF8.self)
        for excluded in [record.id.uuidString, baseline.uuidString, verification.uuidString, editID.uuidString,
                         "PRIVATE_GUIDED_GOAL", "PRIVATE_GUIDED_RAW_OUTPUT", "test_answer", "main.py", "answer = 2", root.url.path, draft.command.commandLine] {
            #expect(!wire.contains(excluded))
        }
        let denied = try #require(try await call(reader, SyncRequest(operation: .perform, command: complete.command(.openOnMac))).receipt)
        #expect(denied.problem == .denied && host.destination == nil)
        try model.workflowRecovery.delete(record.id, root: root)
        #expect(host.guidedGrant == nil)
        await #expect(throws: SyncProblem.missing) { try await call(reader, SyncRequest(operation: .document, ref: ref)) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_NODE_NAMED_FIXTURE"] == "1"))
    func linkedNamedTestThatChangesReviewedSourceKeepsActualExitButNeverClaimsPass() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true), project = ScratchProject()
        let model = fixture.model, host = model.workspaceHost
        defer { host.transport.stop(); project.cleanup(); fixture.cleanup() }
        try project.write("package.json", #"{"name":"fixture","private":true,"type":"module"}"#)
        try project.write("drift.test.js", """
            import test from 'node:test';
            import { appendFileSync } from 'node:fs';
            test('SourceDrift', () => appendFileSync(new URL(import.meta.url), '\\n// synthetic change'));
            """)
        try project.write("other.test.js", "import test from 'node:test'; test('SourceDrift', () => { throw Error('unselected duplicate'); });")
        await model.newSession()
        model.coding.open(project.url)
        try await wait { !model.coding.reading }
        let root = try #require(model.coding.root), index = try #require(model.coding.index)
        let session = try #require(model.current?.id)
        let catalog = try ProjectTestCatalog.load(index: index)
        let candidate = try #require(catalog.entries.first(where: { $0.path == "drift.test.js" }))
        let selected = try catalog.selection(candidate, index: index)
        let command = selected.command
        try model.projectActions.request(.check(command), root: root, session: session)
        let request = try #require(model.projectActions.pending?.id)
        host.prepare()
        host.transport.start(name: "Synthetic drift fixture Mac", port: 0)
        let reader = DeviceLinkClient(store: .memory())
        _ = try await pair(host.transport, reader, access: .read)
        #expect(await model.projectActions.approve(request, model: model))
        for _ in 0..<500 where model.projectActions.busy { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!model.projectActions.busy)
        let modified = try root.read("drift.test.js")
        #expect(!modified.sameVersion(as: selected.file) && modified.text.hasSuffix("// synthetic change"))
        #expect(!model.projectActions.output.contains("unselected duplicate"))
        #expect(model.projectActions.lastTestObservation?.actualExit == 0)
        #expect(model.projectActions.lastTestObservation?.execution == .unconfirmed)
        let ref = SyncRef(area: .code, id: "activity:" + request.uuidString)
        let doc = try #require(try await call(reader, SyncRequest(operation: .document, ref: ref)).document)
        let receipt = try #require(doc.codingReceipt)
        #expect(receipt.check?.actualExit == 0 && receipt.check?.reviewedSourceChanged == true)
        #expect(receipt.check?.observation == .unconfirmed && receipt.check?.observedCount == nil)
        #expect(receipt.displayState == .checkUnconfirmed && !receipt.supportsTestPass)
        #expect(receipt.events.last?.kind == .needsInspection)
        #expect(receipt.check?.explanation.contains("source changed") == true)
        let guided = try #require(CodingWorkflowEvidence.capture(request: request, command: command,
            events: model.projectActions.events, status: model.projectActions.status,
            output: model.projectActions.output, observation: model.projectActions.lastTestObservation, runner: candidate.runner))
        #expect(guided.execution == .reviewedSourceChanged && !guided.confirmedSuccess)
        let wire = String(decoding: try SyncCodec.encode(doc), as: UTF8.self)
        #expect(!wire.contains("SourceDrift") && !wire.contains("drift.test.js") && !wire.contains(root.url.path))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CLIPPY_FIXTURE"] == "1"))
    func linkedClippyQualityReceiptsAndSelectedDiagnosticsNegotiateExactRunnerCompatibility() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true), project = ScratchProject()
        let model = fixture.model, host = model.workspaceHost
        defer { host.transport.stop(); project.cleanup(); fixture.cleanup() }
        try project.write("Cargo.toml", """
            [package]
            name = "chipmunk_clippy_phone_fixture"
            version = "0.1.0"
            edition = "2021"
            """)
        try project.write("src/lib.rs", "pub fn answer() -> i32 {\n    let answer = 42;\n    answer\n}\n")
        await model.newSession()
        model.coding.open(project.url)
        try await wait { !model.coding.reading }
        let root = try #require(model.coding.root), session = try #require(model.current?.id)
        let runner = try #require(ProjectCheck(rawValue: "Rust Clippy"))
        let command = try #require(runner.process(in: root))
        #expect(runner.isQualityCheck && command.arguments == ["clippy", "--offline", "--all-targets", "--", "-D", "warnings"])
        host.prepare()
        host.transport.start(name: "Synthetic Clippy fixture Mac", port: 0)
        let reader = DeviceLinkClient(store: .memory())
        let peer = try await pair(host.transport, reader, access: .read)

        try model.projectActions.request(.check(command), root: root, session: session)
        let failureID = try #require(model.projectActions.pending?.id)
        #expect(await model.projectActions.approve(failureID, model: model))
        for _ in 0..<500 where model.projectActions.busy { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!model.projectActions.busy)
        try await wait { !model.coding.reading }
        let failedRef = SyncRef(area: .code, id: "activity:" + failureID.uuidString)
        let failed = try #require(try await call(reader, SyncRequest(operation: .document, ref: failedRef)).document)
        #expect(failed.codingReceipt?.check?.runner == .rustClippy)
        #expect(failed.codingReceipt?.check?.actualExit != 0)
        #expect(failed.codingReceipt?.check?.observation == .qualityOnly)
        #expect(failed.codingReceipt?.displayState == .failed && failed.codingReceipt?.supportsTestPass == false)

        // Simulate a prior report/diagnostics-capable client on the same
        // authenticated peer, without support for the new typed enums.
        func old(_ request: SyncRequest) async throws -> SyncResponse {
            var older = request
            older.liveCodingShares = true; older.liveCodingDiagnostics = true; older.liveGuidedCodingProgress = true
            return try await legacyCall(reader, older)
        }
        let oldFailure = try #require(try await old(SyncRequest(operation: .document, ref: failedRef)).document)
        #expect(oldFailure.codingReceipt?.check == nil && oldFailure.codingReceipt?.displayState == .failed)
        #expect(oldFailure.codingReceipt?.events == failed.codingReceipt?.events)
        #expect(oldFailure.codingReceipt?.supportsTestPass == false)
        let oldFailureWire = String(decoding: try SyncCodec.encode(oldFailure), as: UTF8.self)
        #expect(!oldFailureWire.contains("Rust Clippy") && !oldFailureWire.contains("qualityOnly"))

        let source = try host.diagnosticSource()
        let selected = try #require(source.rows.first(where: { $0.source == "src/lib.rs" && $0.severity == .error }))
        let preview = try host.prepareDiagnosticShare(source, selected: [selected.id], with: peer)
        try host.confirmDiagnosticShare(preview.id)
        let diagnosticRef = preview.projection.ref
        let current = try #require(try await call(reader, SyncRequest(operation: .document, ref: diagnosticRef)).document)
        #expect(current.codingDiagnostics?.evidence.runner == .rustClippy && current.codingDiagnostics?.rows == [selected])
        let oldCatalog = try #require(try await old(SyncRequest(operation: .catalog)).catalog)
        #expect(!oldCatalog.entries.contains(where: { $0.ref == diagnosticRef }))
        await #expect(throws: SyncProblem.missing) { try await old(SyncRequest(operation: .document, ref: diagnosticRef)) }

        let file = try root.read("src/lib.rs")
        let edit = try ProjectEdit(file: file, replacement: "pub fn answer() -> i32 {\n    42\n}\n")
        try model.projectActions.request(.edit(edit), root: root, session: session)
        let editID = try #require(model.projectActions.pending?.id)
        #expect(await model.projectActions.approve(editID, model: model))
        #expect(host.diagnosticGrant == nil)
        try await wait("settled Clippy repair refresh before fresh check review") { !model.coding.reading }
        try model.projectActions.request(.check(command), root: root, session: session)
        let passID = try #require(model.projectActions.pending?.id)
        #expect(await model.projectActions.approve(passID, model: model))
        for _ in 0..<500 where model.projectActions.busy { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!model.projectActions.busy)
        let passRef = SyncRef(area: .code, id: "activity:" + passID.uuidString)
        let passed = try #require(try await call(reader, SyncRequest(operation: .document, ref: passRef)).document)
        #expect(passed.codingReceipt?.check?.runner == .rustClippy && passed.codingReceipt?.check?.actualExit == 0)
        #expect(passed.codingReceipt?.check?.observation == .qualityOnly && passed.codingReceipt?.check?.observedCount == nil)
        #expect(passed.codingReceipt?.displayState == .completedQualityCheck && passed.codingReceipt?.supportsTestPass == false)
        let oldPass = try #require(try await old(SyncRequest(operation: .document, ref: passRef)).document)
        #expect(oldPass.codingReceipt?.check == nil && oldPass.codingReceipt?.displayState == .finishedUnknown)
        #expect(oldPass.codingReceipt?.supportsTestPass == false)
        let oldPassWire = String(decoding: try SyncCodec.encode(oldPass), as: UTF8.self)
        #expect(!oldPassWire.contains("Rust Clippy") && !oldPassWire.contains("completedQualityCheck"))
        let guided = try #require(CodingWorkflowEvidence.capture(request: passID, command: command,
            events: model.projectActions.events, status: model.projectActions.status, output: model.projectActions.output,
            observation: model.projectActions.lastTestObservation, runner: runner))
        #expect(guided.execution == .qualityOnly && guided.confirmedQuality && !guided.confirmedSuccess)
    }

    @Test func selectedCheckDiagnosticsRequiresCurrentExactOwnerPreviewAndRevokesOnNewRun() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true), project = ScratchProject()
        let model = fixture.model, host = model.workspaceHost
        defer { host.transport.stop(); project.cleanup(); fixture.cleanup() }
        try project.write("requirements.txt", "# dependency-free synthetic fixture\n")
        try project.write("test_fixture.py", """
            import unittest
            class Fixture(unittest.TestCase):
                def test_one(self):
                    print("test_fixture.py:3:4: error: SELECTED_SYNTHETIC_CAFE_café")
                    print("test_fixture.py:4:5: warning: UNSHARED_DIAGNOSTIC")
                    print("/private/external/fixture.py:7:2: error: UNMAPPED_DIAGNOSTIC")
                    print("UNSELECTED_RAW_STREAM")
                    self.fail("synthetic fixture failure")
            """)
        await model.newSession()
        model.coding.open(project.url)
        try await wait { !model.coding.reading }
        let root = try #require(model.coding.root)
        let session = try #require(model.current?.id)
        let command = try #require(ProjectCheck.python.process(in: root))
        host.prepare()
        host.transport.start(name: "Synthetic fixture Mac", port: 0)
        let controller = DeviceLinkClient(store: .memory()), other = DeviceLinkClient(store: .memory())
        let peer = try await pair(host.transport, controller, access: .control)
        _ = try await pair(host.transport, other, access: .read)
        #expect(throws: SyncProblem.stale) { try host.diagnosticSource() }

        try model.projectActions.request(.check(command), root: root, session: session)
        let request = try #require(model.projectActions.pending?.id)
        #expect(await model.projectActions.approve(request, model: model))
        for _ in 0..<500 where model.projectActions.busy { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!model.projectActions.busy)
        try await wait { !model.coding.reading }
        let source = try host.diagnosticSource()
        #expect(source.requestID == request && source.evidence.actualExit != 0)
        let exact = try #require(source.rows.first(where: { $0.message.contains("SELECTED_SYNTHETIC_CAFE") }))
        #expect(exact.source == "test_fixture.py" && exact.line == 3 && exact.column == 4)
        let unmapped = try #require(source.rows.first(where: { $0.message.contains("UNMAPPED_DIAGNOSTIC") }))
        #expect(unmapped.source == nil)
        #expect(throws: SyncProblem.invalid) { try host.prepareDiagnosticShare(source, selected: [], with: peer) }

        let preview = try host.prepareDiagnosticShare(source, selected: [exact.id], with: peer)
        let ref = preview.projection.ref
        #expect(preview.projection.rows.count == 1 && preview.projection.rows.first == exact)
        await #expect(throws: SyncProblem.missing) { try await call(controller, SyncRequest(operation: .document, ref: ref)) }
        try host.confirmDiagnosticShare(preview.id)
        #expect(host.diagnosticGrant?.id == preview.id)
        #expect(throws: SyncProblem.stale) { try host.confirmDiagnosticShare(preview.id) }
        let entries = try #require(try await call(controller, SyncRequest(operation: .catalog)).catalog)
        #expect(entries.entries.contains(where: { $0.ref == ref && $0.ref.isLiveCodingDetail }))
        let hidden = try #require(try await call(other, SyncRequest(operation: .catalog)).catalog)
        #expect(!hidden.entries.contains(where: { $0.ref == ref }))
        await #expect(throws: SyncProblem.missing) { try await call(other, SyncRequest(operation: .document, ref: ref)) }
        // Even a prior client that handles other live coding grants has to
        // independently opt in to this new typed, expiring diagnostic view.
        var previousClient = SyncRequest(operation: .document, ref: ref)
        previousClient.liveCodingShares = true
        let previousBytes = try SyncCodec.encode(previousClient)
        let previousReply = try await controller.send(previousBytes)
        #expect(throws: SyncProblem.missing) { try SyncCodec.response(previousReply, for: previousClient) }
        let doc = try #require(try await call(controller, SyncRequest(operation: .document, ref: ref)).document)
        #expect(doc.actions.isEmpty && doc.codingDiagnostics?.rows.first == exact)
        #expect(doc.blocks.allSatisfy { $0.kind == .status && $0.link == nil })
        let wire = String(decoding: try SyncCodec.encode(doc), as: UTF8.self)
        #expect(wire.contains("SELECTED_SYNTHETIC_CAFE") && wire.contains("test_fixture.py"))
        for excluded in ["UNSHARED_DIAGNOSTIC", "UNMAPPED_DIAGNOSTIC", "/private/external", "UNSELECTED_RAW_STREAM", root.url.path, command.commandLine] {
            #expect(!wire.contains(excluded))
        }
        let action = try #require(try await call(controller, SyncRequest(operation: .perform, command: doc.command(.openOnMac))).receipt)
        #expect(action.problem == .denied && host.destination == nil)

        let stale = try host.prepareDiagnosticShare(source, selected: [exact.id], with: peer)
        try await wait("settled diagnostic project before a distinct new check") { !model.coding.reading }
        try model.projectActions.request(.check(command), root: root, session: session)
        let rerun = try #require(model.projectActions.pending?.id)
        #expect(await model.projectActions.approve(rerun, model: model))
        #expect(host.diagnosticGrant == nil)
        for _ in 0..<500 where model.projectActions.busy { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!model.projectActions.busy)
        try await wait { !model.coding.reading }
        #expect(throws: SyncProblem.stale) { try host.confirmDiagnosticShare(stale.id) }
        await #expect(throws: SyncProblem.missing) { try await call(controller, SyncRequest(operation: .document, ref: ref)) }
        let newSource = try host.diagnosticSource()
        #expect(newSource.requestID == rerun)
        let newExact = try #require(newSource.rows.first(where: { $0.message.contains("SELECTED_SYNTHETIC_CAFE") }))
        let expiry = try host.prepareDiagnosticShare(newSource, selected: [newExact.id], with: peer)
        try host.confirmDiagnosticShare(expiry.id)
        let ends = try #require(host.diagnosticGrant?.expires)
        #expect(host.sharedDiagnostics(for: peer, now: ends) == nil && host.diagnosticGrant == nil)

        let scope = try host.prepareDiagnosticShare(newSource, selected: [newExact.id], with: peer)
        try host.confirmDiagnosticShare(scope.id)
        model.coding.close()
        #expect(host.diagnosticGrant == nil)
        model.coding.open(project.url)
        try await wait { !model.coding.reading }
        await #expect(throws: SyncProblem.missing) { try await call(controller, SyncRequest(operation: .document, ref: scope.projection.ref)) }
    }

    @Test func sharedCodeReportSeparatesLiveRoleProgressFromExactSnapshotAndRevokesScope() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true), project = ScratchProject()
        let model = fixture.model, host = model.workspaceHost
        defer { host.transport.stop(); project.cleanup(); fixture.cleanup() }
        try project.write("Example.swift", "let source = 1\n")
        await model.newSession()
        model.coding.open(project.url)
        try await wait { !model.coding.reading }
        let root = try #require(model.coding.root), endpoint = try #require(model.endpoint)
        let scope = ProjectSubagentScope(root: root, endpoint: endpoint)
        let now = Date()
        var record = ProjectSubagentRecord(id: UUID(), scope: scope, created: now, updated: now,
            title: "SYNTHETIC_PRIVATE_TITLE", modelName: model.selectedModel,
            brief: "SYNTHETIC_PRIVATE_BRIEF", paths: ["Example.swift"],
            results: [.init(role: .reviewer), .init(role: .tester)], phase: .working, issue: nil)
        try model.subagentHistory.begin(record)
        host.prepare()
        host.transport.start(name: "Fixture Mac", port: 0)
        let reader = DeviceLinkClient(store: .memory()), other = DeviceLinkClient(store: .memory())
        let peer = try await pair(host.transport, reader, access: .read)
        _ = try await pair(host.transport, other, access: .control)

        let preview = try host.prepareReportShare(record.id, mode: .progressOnly, with: peer)
        let progressRef = preview.projection.ref
        let before = try #require(try await call(reader, SyncRequest(operation: .catalog)).catalog)
        #expect(!before.entries.contains { $0.ref == progressRef })
        try host.confirmReportShare(preview.id)
        #expect(throws: SyncProblem.stale) { try host.confirmReportShare(preview.id) }
        let shared = try #require(try await call(reader, SyncRequest(operation: .catalog)).catalog)
        #expect(shared.entries.contains { $0.ref == progressRef && $0.flags.contains(.running) })
        let legacy = try #require(try await legacyCall(reader, SyncRequest(operation: .catalog)).catalog)
        #expect(!legacy.entries.contains { $0.ref.isLiveCodingDetail })
        await #expect(throws: SyncProblem.missing) { try await legacyCall(reader, SyncRequest(operation: .document, ref: progressRef)) }
        let legacyCode = try #require(try await legacyCall(reader, SyncRequest(operation: .document,
            ref: .init(area: .code, id: "main"))).document)
        #expect(legacyCode.codingReport == nil && legacyCode.codingReceipt == nil)
        #expect(legacyCode.blocks.allSatisfy { $0.link == nil })
        let hidden = try #require(try await call(other, SyncRequest(operation: .catalog)).catalog)
        #expect(!hidden.entries.contains { $0.ref == progressRef })
        await #expect(throws: SyncProblem.missing) { try await call(other, SyncRequest(operation: .document, ref: progressRef)) }
        let first = try #require(try await call(reader, SyncRequest(operation: .document, ref: progressRef)).document)
        #expect(first.actions.isEmpty && first.codingReport?.mode == .progressOnly)
        #expect(first.codingReport?.snapshot == nil && first.codingReport?.snapshotTitle == nil)
        #expect(first.codingReport?.workers.map(\.state) == [.queued, .queued])
        // Simulate actual persisted progress without starting a model or a
        // tool. A newly generated report may not enter a status-only grant.
        record.results[0].state = .complete
        record.results[0].text = "SYNTHETIC_PRIVATE_OUTPUT let source = 1"
        record.results[1].state = .running
        record.updated = Date()
        try model.subagentHistory.checkpoint(record)
        let progress = try #require(try await call(reader, SyncRequest(operation: .document, ref: progressRef)).document)
        #expect(progress.revision != first.revision)
        #expect(progress.codingReport?.workers.map(\.state) == [.complete, .running])
        let redacted = String(decoding: try SyncCodec.encode(progress), as: UTF8.self)
        for privateValue in ["SYNTHETIC_PRIVATE_TITLE", "SYNTHETIC_PRIVATE_BRIEF", "Example.swift", "SYNTHETIC_PRIVATE_OUTPUT", "let source = 1"] {
            #expect(!redacted.contains(privateValue))
        }
        record.results[1].state = .complete
        record.results[1].text = "Synthetic completeness marker"
        record.phase = .finished; record.updated = Date()
        try model.subagentHistory.checkpoint(record)
        let complete = try #require(try await call(reader, SyncRequest(operation: .document, ref: progressRef)).document)
        #expect(complete.codingReport?.phase == .complete && complete.codingReport?.snapshot == nil)

        let stalePreview = try host.prepareReportShare(record.id, mode: .exactSnapshot, with: peer)
        try model.subagentHistory.rename(record.id, in: scope, to: "Reviewed synthetic renamed report")
        #expect(throws: SyncProblem.stale) { try host.confirmReportShare(stalePreview.id) }
        #expect(host.reportGrant?.id == preview.id)
        let exactPreview = try host.prepareReportShare(record.id, mode: .exactSnapshot, with: peer)
        let exactText = try #require(model.subagentHistory.report(record.id, in: scope)?.report)
        #expect(exactPreview.projection.snapshot?.utf8.elementsEqual(exactText.utf8) == true)
        try host.confirmReportShare(exactPreview.id)
        let snapshotRef = exactPreview.projection.ref
        await #expect(throws: SyncProblem.missing) { try await call(reader, SyncRequest(operation: .document, ref: progressRef)) }
        await #expect(throws: SyncProblem.missing) { try await call(other, SyncRequest(operation: .document, ref: snapshotRef)) }
        let snapshot = try #require(try await call(reader, SyncRequest(operation: .document, ref: snapshotRef)).document)
        await #expect(throws: SyncProblem.missing) { try await legacyCall(reader, SyncRequest(operation: .document, ref: snapshotRef)) }
        #expect(snapshot.codingReport?.snapshot?.utf8.elementsEqual(exactText.utf8) == true)
        #expect(snapshot.actions.isEmpty && snapshot.codingReport?.phase == .complete)
        #expect(snapshot.blocks.first(where: { $0.id == "report-snapshot" })?.text == exactText)
        #expect(!CompanionExportSnapshot.canReview(document: snapshot, blockID: "report-snapshot"))
        await #expect(throws: SyncProblem.denied) { try await call(reader, SyncRequest(operation: .perform, command: snapshot.command(.openOnMac))) }
        #expect(host.destination == nil)

        // Closing and reopening the same project must not restore the share.
        model.coding.close()
        #expect(host.reportGrant == nil)
        model.coding.open(project.url)
        try await wait { !model.coding.reading }
        await #expect(throws: SyncProblem.missing) { try await call(reader, SyncRequest(operation: .document, ref: snapshotRef)) }
        let expiryPreview = try host.prepareReportShare(record.id, mode: .progressOnly, with: peer)
        try host.confirmReportShare(expiryPreview.id)
        let expires = try #require(host.reportGrant?.expires)
        #expect(host.sharedReport(for: peer, now: expires) == nil)
        #expect(host.reportGrant == nil)
        let revokePreview = try host.prepareReportShare(record.id, mode: .exactSnapshot, with: peer)
        try host.confirmReportShare(revokePreview.id)
        host.transport.revoke(peer.id)
        #expect(host.reportGrant == nil)
        let after = try #require(try await call(other, SyncRequest(operation: .catalog)).catalog)
        #expect(!after.entries.contains { $0.ref.isLiveCodingDetail && $0.ref.id.hasPrefix("report:") })
    }

    @Test func companionReportDisappearsWhileInactiveAndReopensOnlyWithCurrentGrant() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true), project = ScratchProject()
        let model = fixture.model, host = model.workspaceHost
        let client = WorkspaceClient(store: .memory(), directory: fixture.directory.appendingPathComponent("drafts"))
        defer { client.disconnect(); host.transport.stop(); project.cleanup(); fixture.cleanup() }
        try project.write("Example.swift", "let synthetic = 2\n")
        await model.newSession()
        model.coding.open(project.url)
        try await wait { !model.coding.reading }
        let root = try #require(model.coding.root), endpoint = try #require(model.endpoint)
        let scope = ProjectSubagentScope(root: root, endpoint: endpoint)
        let now = Date()
        var record = ProjectSubagentRecord(id: UUID(), scope: scope, created: now, updated: now,
            title: "Synthetic report", modelName: model.selectedModel, brief: "synthetic report body",
            paths: ["Example.swift"], results: [.init(role: .reviewer), .init(role: .tester)], phase: .working, issue: nil)
        try model.subagentHistory.begin(record)
        for index in record.results.indices { record.results[index].state = .complete; record.results[index].text = "synthetic finding" }
        record.phase = .finished; record.updated = Date()
        try model.subagentHistory.checkpoint(record)
        host.prepare(); host.transport.start(name: "Fixture Mac", port: 0)
        try await wait("workspace listener ready", diagnostic: { "hosting=\(host.transport.hosting), issue=\(host.transport.issue ?? "none")" }) { host.transport.port != nil }
        host.transport.invite()
        let port = try #require(host.transport.port), code = try #require(host.transport.code)
        let pairing = Task { await client.pair(host: "127.0.0.1", port: port, code: code, name: "Fixture phone", remember: false) }
        defer { pairing.cancel() }
        try await wait("workspace pair verification", diagnostic: { "hosting=\(host.transport.hosting), issue=\(host.transport.issue ?? "none"), accepted=\(host.transport.acceptedConnectionCount), hostStage=\(host.transport.handshakeStage), hostFailure=\(host.transport.handshakeFailure ?? "none"), clientStage=\(client.link.pairingStage), pending=\(host.transport.pending != nil), clientVerified=\(client.link.verification != nil), clientIssue=\(client.issue ?? "none")" }) { host.transport.pending != nil && client.link.verification != nil }
        host.transport.approve(try #require(host.transport.pending?.id), access: .read)
        await pairing.value
        let peer = try #require(client.link.peer)
        let preview = try host.prepareReportShare(record.id, mode: .exactSnapshot, with: peer)
        try host.confirmReportShare(preview.id)
        let reportRef = preview.projection.ref
        await client.refresh(); await client.open(reportRef)
        #expect(client.document?.codingReport?.snapshot == record.report && client.recentViewCount == 0)
        client.setActive(true); client.setActive(false)
        #expect(client.document == nil && !client.online && client.recentViewCount == 0)
        #expect(!client.catalog.entries.contains { $0.ref == reportRef })
        await client.retryConnection()
        #expect(client.online && client.document?.codingReport?.snapshot == record.report)
        host.withdrawReport()
        await client.refresh()
        #expect(client.document == nil && !client.catalog.entries.contains { $0.ref == reportRef })
        #expect(client.recentViewCount == 0)
    }

    @Test func concurrentLedgerWriterCannotReplayOrRecoverLiveIntentAndSequentialReceiptsRemainExact() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = SyncLedger(directory: directory), second = SyncLedger(directory: directory)
        let device = UUID(), command = SyncCommand(action: .newProject, title: "Synthetic first")
        var performed = 0, started = false
        var release: CheckedContinuation<Void, Never>?
        let task = Task { @MainActor in
            try await first.perform(command, device: device) {
                started = true; performed += 1
                await withCheckedContinuation { release = $0 }
                return SyncRef(area: .projects, id: "first")
            }
        }
        defer { release?.resume(); task.cancel() }
        try await wait { started && release != nil }
        #expect(first.writing)
        #expect(!second.canProveNeverRecorded(command))
        #expect(throws: SyncProblem.busy) { try second.receipt(command.id, device: device) }
        await #expect(throws: SyncProblem.busy) {
            try await second.perform(command, device: device) { performed += 1; return nil }
        }
        #expect(performed == 1)
        release?.resume(); release = nil
        let receipt = try await task.value
        #expect(!first.writing && receipt.problem == nil)
        #expect(try second.receipt(command.id, device: device) == receipt)
        let duplicate = try await second.perform(command, device: device) { performed += 1; return nil }
        #expect(duplicate == receipt && performed == 1)
        #expect(!second.canProveNeverRecorded(command))
        let next = SyncCommand(action: .newProject, title: "Synthetic second")
        #expect(second.canProveNeverRecorded(next))
        let archive = directory.appendingPathComponent("device-operations.json")
        let olderBytes = try Data(contentsOf: archive)
        let secondReceipt = try await second.perform(next, device: device) { performed += 1; return SyncRef(area: .projects, id: "second") }
        #expect(try first.receipt(next.id, device: device) == secondReceipt)
        let third = SyncCommand(action: .newProject, title: "Synthetic third")
        let thirdReceipt = try await first.perform(third, device: device) { performed += 1; return SyncRef(area: .projects, id: "third") }
        #expect(try second.receipt(third.id, device: device) == thirdReceipt)
        #expect(performed == 3)
        // A noncooperating restore of older valid bytes must not silently
        // erase a live operation from this instance's knowledge or certify
        // a new non-dispatch path. No actual action closure is called.
        try olderBytes.write(to: archive, options: .atomic)
        let rejected = SyncCommand(action: .newProject, title: "Never dispatched")
        #expect(!first.canProveNeverRecorded(rejected))
        await #expect(throws: SyncProblem.unsaved) {
            try await first.perform(rejected, device: device) { performed += 1; return nil }
        }
        #expect(performed == 3 && first.unavailable)
        #expect(try Data(contentsOf: archive) == olderBytes)
    }

    @Test func interruptedIntentIsRecoveredOnlyWhenExclusiveWriterIsAvailable() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID(), device = UUID(), library = UUID()
        struct Row: Codable { let id: UUID; let device: UUID; let fingerprint: Data; let recorded: Date; let response: SyncReceipt? }
        struct Archive: Codable { var version = 1; let library: UUID; let rows: [Row] }
        let storage = WorkspaceArchive(directory: directory, filename: "device-operations.json", limit: 4 * 1024 * 1024)
        let writer = try storage.acquireWriter()
        try storage.save(Archive(library: library, rows: [.init(id: id, device: device, fingerprint: Data(repeating: 0, count: 32), recorded: Date(), response: nil)]))
        let active = SyncLedger(directory: directory)
        #expect(throws: SyncProblem.busy) { try active.receipt(id, device: device) }
        WorkspaceArchiveStamp.releaseWriter(writer)
        let recovered = try active.receipt(id, device: device)
        #expect(recovered.problem == .interrupted)
        let reopened = SyncLedger(directory: directory)
        #expect(try reopened.receipt(id, device: device) == recovered)
        let row = try #require(try storage.load(Archive.self)?.rows.first)
        #expect(row.response == recovered)
    }

    @Test func damagedLedgerRejectsMutationAndDuplicateCommandsDontRunAgain() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = SyncLedger(directory: directory)
        let device = UUID()
        let command = SyncCommand(action: .newProject, title: "Synthetic")
        var performed = 0
        let first = try await ledger.perform(command, device: device) { performed += 1; return SyncRef(area: .projects, id: "fixture") }
        let again = try await ledger.perform(command, device: device) { performed += 1; return nil }
        #expect(first == again && performed == 1)
        let reloaded = SyncLedger(directory: directory)
        #expect(try reloaded.receipt(command.id, device: device) == first)
        var altered = command; altered.title = "Different"
        await #expect(throws: SyncProblem.invalid) { try await reloaded.perform(altered, device: device) { nil } }
        try Data("broken".utf8).write(to: directory.appendingPathComponent("device-operations.json"))
        let broken = SyncLedger(directory: directory)
        #expect(throws: SyncProblem.unsaved) { try broken.prepare() }
    }
}
