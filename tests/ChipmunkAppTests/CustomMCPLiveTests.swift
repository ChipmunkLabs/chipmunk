import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct CustomMCPLiveTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CUSTOM_MCP_LIVE"] == "1"))
    func realLoopbackDiscoveryAndOneShotToolCall() async throws {
        let endpoint = try #require(ProcessInfo.processInfo.environment["CHIPMUNK_CUSTOM_MCP_ENDPOINT"])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MCPNativeLive-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = CustomMCPRegistry(directory: root)
        try registry.add(name: "Synthetic local MCP", endpoint: endpoint)
        let definition = try #require(registry.definitions.first)
        try await registry.discover(definition.id)
        #expect(registry.discoveries[definition.id]?.tools.map(\.name) == ["echo_fixture"])
        let review = try registry.review(definition: definition.id, tool: "echo_fixture", arguments: "{\"text\":\"synthetic proof\"}")
        #expect(registry.confirm(review.id))
        #expect(!registry.confirm(review.id))
        for _ in 0..<300 where registry.activeID != nil { try await Task.sleep(for: .milliseconds(100)) }
        guard case .completed(let output, false) = registry.outcome(review.id) else {
            Issue.record("Expected real loopback fixture result, got \(String(describing: registry.outcome(review.id)))")
            return
        }
        #expect(output.contains("call-1: SYNTHETIC PROOF"))
        let restored = CustomMCPRegistry(directory: root)
        #expect(restored.auditRecords.map(\.state) == [.completed] && restored.auditRecords.first?.id == review.id)
        #expect(restored.enabledProfiles.isEmpty && restored.outcome(review.id) == nil)
        print("Actual disposable loopback MCP response: \(output)")
    }
}

@MainActor
extension CustomMCPLiveTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CUSTOM_MCP_RUNBOOK_LIVE"] == "1"))
    func realLoopbackRunbookCreatesAndReadsOnlyAfterSeparateApprovals() async throws {
        let endpoint = try #require(ProcessInfo.processInfo.environment["CHIPMUNK_CUSTOM_MCP_ENDPOINT"])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MCPNativeLive-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = CustomMCPRegistry(directory: root)
        try registry.add(name: "Synthetic notes MCP", endpoint: endpoint)
        let definition = try #require(registry.definitions.first)
        try await registry.discover(definition.id)
        #expect(registry.discoveries[definition.id]?.tools.map(\.name) == ["echo_fixture", "write_note_fixture", "read_note_fixture"])
        let scope = CustomMCPScope.project(UUID())
        let key = "runbook-" + UUID().uuidString.lowercased()
        let writeArgs = "{\"key\":\"\(key)\",\"text\":\"synthetic reviewed evidence\"}"
        let readArgs = "{\"key\":\"\(key)\"}"
        let writer = try registry.saveProfile(name: "Create synthetic note", definition: definition.id, tool: "write_note_fixture", scope: scope, arguments: writeArgs)
        let reader = try registry.saveProfile(name: "Verify synthetic note", definition: definition.id, tool: "read_note_fixture", scope: scope, arguments: readArgs)
        let runbook = try registry.saveRunbook(name: "Create then verify", scope: scope, profileIDs: [writer.id, reader.id])
        #expect(throws: CustomMCPProblem.self) { try registry.beginRunbook(runbook.id, scope: scope, origin: nil) }
        try registry.enableProfile(writer.id, scope: scope)
        try registry.enableProfile(reader.id, scope: scope)
        let run = try registry.beginRunbook(runbook.id, scope: scope, origin: nil)
        #expect(registry.auditRecords.isEmpty)
        let first = try registry.reviewRunbookStep(run.id, arguments: writeArgs, scope: scope, origin: nil)
        #expect(first.tool.name == "write_note_fixture" && registry.auditRecords.isEmpty)
        #expect(registry.confirm(first.id, authorized: { $0 == scope }))
        #expect(!registry.confirm(first.id, authorized: { $0 == scope }))
        try await settleRunbookFixture(registry)
        guard case .completed(let created, false) = registry.outcome(first.id) else { Issue.record("Expected actual creation response"); return }
        #expect(created.contains("Created synthetic note \(key)"))
        #expect(registry.auditRecords.count == 1)
        #expect(registry.runbookRun?.phase == .reviewResult(first.id))
        try registry.continueRunbook(run.id, scope: scope, origin: nil)
        #expect(registry.auditRecords.count == 1)
        let second = try registry.reviewRunbookStep(run.id, arguments: readArgs, scope: scope, origin: nil)
        #expect(second.tool.name == "read_note_fixture" && registry.auditRecords.count == 1)
        #expect(registry.confirm(second.id, authorized: { $0 == scope }))
        try await settleRunbookFixture(registry)
        guard case .completed(let read, false) = registry.outcome(second.id) else { Issue.record("Expected actual read response"); return }
        #expect(read.contains("synthetic reviewed evidence"))
        #expect(registry.auditRecords.map(\.runbookLink?.step) == [2, 1])
        try registry.continueRunbook(run.id, scope: scope, origin: nil)
        #expect(registry.runbookRun?.phase == .completed)
        registry.dismissRunbook(run.id)
        // A genuinely repeated non-idempotent write returns a server error;
        // it was separately approved in this disposable fixture, not replayed.
        let repeatRun = try registry.beginRunbook(runbook.id, scope: scope, origin: nil)
        let duplicate = try registry.reviewRunbookStep(repeatRun.id, arguments: writeArgs, scope: scope, origin: nil)
        #expect(registry.confirm(duplicate.id, authorized: { $0 == scope }))
        try await settleRunbookFixture(registry)
        guard case .completed(let rejected, true) = registry.outcome(duplicate.id) else { Issue.record("Expected duplicate-create tool error"); return }
        #expect(rejected.contains("already exists; left unchanged"))
        #expect(registry.runbookRun?.phase == .stopped)
        #expect(registry.auditRecords.count == 3) // Did not run the later read.
        let restored = CustomMCPRegistry(directory: root)
        #expect(restored.auditRecords == registry.auditRecords && restored.auditRecords.map(\.state) == [.toolError,.completed,.completed])
        #expect(restored.enabledProfiles.isEmpty && restored.runbookRun == nil && restored.outcome(second.id) == nil)
        print("Actual local runbook verified synthetic create, exact read, and duplicate-create stop.")
    }

    private func settleRunbookFixture(_ registry: CustomMCPRegistry) async throws {
        for _ in 0..<300 where registry.activeID != nil { try await Task.sleep(for: .milliseconds(100)) }
        try #require(registry.activeID == nil)
    }
}

@MainActor
extension CustomMCPLiveTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CUSTOM_MCP_MODERN_LIVE"] == "1"))
    func realStatelessLoopbackMirrorsExactReviewedHeadersAndCreatesAndReads() async throws {
        let endpoint = try #require(ProcessInfo.processInfo.environment["CHIPMUNK_CUSTOM_MCP_ENDPOINT"])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MCPNativeLive-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = CustomMCPRegistry(directory: root)
        try registry.add(name: "Synthetic stateless MCP", endpoint: endpoint, mode: .stateless2026)
        let definition = try #require(registry.definitions.first)
        try await registry.discover(definition.id)
        let discovery = try #require(registry.discoveries[definition.id])
        #expect(discovery.tools.map(\.name) == ["echo_fixture", "write_note_fixture", "read_note_fixture"])
        #expect(discovery.excludedTools.count == 1)
        let echo = try registry.review(definition: definition.id, tool: "echo_fixture", arguments: "{\"text\":\"한글 reviewed \"}")
        #expect(echo.mirroredHeaders.count == 1)
        #expect(registry.confirm(echo.id))
        #expect(!registry.confirm(echo.id))
        try await settleRunbookFixture(registry)
        guard case .completed(let echoed, false) = registry.outcome(echo.id) else { Issue.record("Expected mirrored Unicode result"); return }
        #expect(echoed.contains("한글 REVIEWED"))
        let key = "modern-" + UUID().uuidString.lowercased()
        let scope = CustomMCPScope.project(UUID())
        let writeArgs = "{\"key\":\"\(key)\",\"text\":\"stateless exact evidence\"}"
        let readArgs = "{\"key\":\"\(key)\"}"
        let writer = try registry.saveProfile(name: "Create", definition: definition.id, tool: "write_note_fixture", scope: scope, arguments: writeArgs)
        let reader = try registry.saveProfile(name: "Read", definition: definition.id, tool: "read_note_fixture", scope: scope, arguments: readArgs)
        try registry.enableProfile(writer.id, scope: scope)
        try registry.enableProfile(reader.id, scope: scope)
        let runbook = try registry.saveRunbook(name: "Create then read", scope: scope, profileIDs: [writer.id, reader.id])
        let run = try registry.beginRunbook(runbook.id, scope: scope, origin: nil)
        let first = try registry.reviewRunbookStep(run.id, arguments: writeArgs, scope: scope, origin: nil)
        #expect(first.mirroredHeaders.count == 1)
        #expect(registry.confirm(first.id, authorized: { $0 == scope }))
        try await settleRunbookFixture(registry)
        guard case .completed(let created, false) = registry.outcome(first.id) else { Issue.record("Expected stateless creation"); return }
        #expect(created.contains(key))
        try registry.continueRunbook(run.id, scope: scope, origin: nil)
        let second = try registry.reviewRunbookStep(run.id, arguments: readArgs, scope: scope, origin: nil)
        #expect(registry.confirm(second.id, authorized: { $0 == scope }))
        try await settleRunbookFixture(registry)
        guard case .completed(let read, false) = registry.outcome(second.id) else { Issue.record("Expected stateless read"); return }
        #expect(read.contains("stateless exact evidence"))
        try registry.continueRunbook(run.id, scope: scope, origin: nil)
        #expect(registry.runbookRun?.phase == .completed)
        let restored = CustomMCPRegistry(directory: root)
        #expect(restored.auditRecords == registry.auditRecords && restored.auditRecords.map(\.state) == [.completed,.completed,.completed])
        #expect(restored.enabledProfiles.isEmpty && restored.runbookRun == nil && restored.outcome(second.id) == nil)
        print("Actual stateless fixture verified mirrored Unicode and independently approved write/read")
    }
}
