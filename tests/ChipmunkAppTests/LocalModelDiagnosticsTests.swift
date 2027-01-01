import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct LocalModelDiagnosticsTests {
    private func snapshot(endpoint: LocalAPIEndpoint? = LocalAPIEndpoint("http://127.0.0.1:9876/private-route/v1"),
                          connected: Bool = false, checking: Bool = false, credentialIssue: Bool = false,
                          apple: FirstConnectionAvailability = .ready,
                          models: [ModelInfo] = [], selected: String = "", chip: String = "",
                          detail: String? = nil, action: ChatErrorNotice.Action? = .retryConnection) -> LocalModelDiagnostic {
        let notice = ChatErrorNotice(title: "private-title", message: "private-message", detail: detail, action: action)
        return LocalModelDiagnostic(endpoint: endpoint, connected: connected, checking: checking,
                                    credentialIssue: credentialIssue, hasAPIKey: true, availability: apple,
                                    models: models, selected: selected, chipSelected: chip, notice: notice)
    }

    @Test func actionableCatalogFailuresNeverPretendGenerationWasTested() {
        #expect(snapshot(detail: "HTTP 401: secret-key").state == .unauthorized(401))
        #expect(snapshot(detail: "HTTP 403").state == .unauthorized(403))
        #expect(snapshot(detail: "HTTP 404").state == .wrongEndpoint(404))
        #expect(snapshot(detail: "HTTP 405").state == .wrongEndpoint(405))
        #expect(snapshot(detail: "HTTP 307").state == .refusedRedirect(307))
        #expect(snapshot(detail: "HTTP 429").state == .rateLimited)
        #expect(snapshot(detail: "HTTP 503").state == .serverError(503))
        #expect(snapshot(detail: "HTTP 400").state == .httpError(400))
        #expect(snapshot(detail: "unexpected /v1/models response").state == .incompatibleCatalog)
        #expect(snapshot(detail: "HTTP 401 spoof").state == .unreachable)
        #expect(snapshot(detail: "HTTP 401", action: .retryLastReply).state == .unreachable)
        #expect(snapshot(credentialIssue: true, detail: "HTTP 401").state == .credential)
        #expect(snapshot(checking: true, detail: "HTTP 401").state == .checking)
        #expect(snapshot(connected: true).state == .noModels)
    }

    @Test func appleUsesAvailabilityAndUnknownCatalogDoesNotClaimMissingModels() {
        #expect(snapshot(endpoint: nil, connected: true, detail: "HTTP 401").state == .noRoute)
        #expect(snapshot(endpoint: .onDevice, apple: .needsOS).state == .appleUnavailable(.needsOS))
        #expect(snapshot(endpoint: .onDevice, apple: .needsDevice).state == .appleUnavailable(.needsDevice))
        #expect(snapshot(endpoint: .onDevice, apple: .needsEnablement).state == .appleUnavailable(.needsEnablement))
        #expect(snapshot(endpoint: .onDevice, apple: .needsAssets).state == .appleUnavailable(.needsAssets))
        #expect(snapshot(endpoint: .onDevice, apple: .ready).state == .appleCatalogUnconfirmed)
        #expect(snapshot(selected: "secret-model").chatSelection == .unchecked)
        #expect(snapshot(connected: true, selected: "secret-model").chatSelection == .missing)
    }

    @Test func supportReportExcludesUntrustedStringsEvenOnFailureAndShowsOnlyMetadata() {
        let model = ModelInfo(name: "private-model-identifier", modelType: "private-class", maxModelLen: 4096,
                              effortLevels: ["private-effort", "high"])
        let ready = snapshot(connected: true, models: [model], selected: model.name, chip: "private-other-model")
        #expect(ready.modelCount == 1 && ready.contextWindow == 4096 && ready.effortControl == true)
        #expect(ready.chatSelection == .available && ready.chipSelection == .missing)
        let failed = snapshot(selected: model.name, detail: "HTTP 401: secret-bearer-token /Users/private-user/chat")
        for report in [ready.redactedReport, failed.redactedReport] {
            for secret in ["9876", "private-route", "private-model-identifier", "private-other-model",
                           "private-class", "private-effort", "private-title", "private-message",
                           "secret-bearer-token", "private-user"] {
                #expect(!report.contains(secret))
            }
        }
        #expect(ready.redactedReport.contains("4096 tokens"))
        #expect(ready.redactedReport.contains("does not prove"))
        #expect(failed.redactedReport.contains("401"))
        #expect(failed.redactedReport.contains("Advertised context: Unknown"))
    }

    @Test func diagnosticsReadExistingFixtureModelWithoutProbeOrGeneration() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        let info = LocalModelDiagnostic(endpoint: model.endpoint, connected: model.connection.isConnected,
                                        checking: model.discoveringModels, credentialIssue: model.credentialIssue != nil,
                                        hasAPIKey: model.hasAPIKey, availability: .unavailable, models: model.models,
                                        selected: model.selectedModel, chipSelected: model.chip.modelID, notice: model.errorNotice)
        #expect(info.state == .ready && info.modelCount == 2)
        #expect(info.checkedAt == nil)
        #expect(!model.isGenerating && model.chip.messages.isEmpty && model.sessions.isEmpty)
    }
}
