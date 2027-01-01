import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct FirstConnectionTests {
    @Test func freshProfileSelectsOnlyAvailableKeylessLocalRouteOnce() throws {
        let suite = "first-provider-" + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { prefs.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(FirstLaunchPolicy.freshLibrary(folder))
        func choose(_ available: Bool, autoLoad: Bool = true, saved: LocalAPIEndpoint? = nil,
                    savedCredential: Bool = false, suspended: Bool = false) -> LocalAPIEndpoint? {
            FirstLaunchPolicy.initialEndpoint(preferences: prefs, libraryDirectory: folder,
                                             configured: saved, hasSavedCredential: savedCredential,
                                             hasSuspendedProvider: suspended, appleAvailable: available,
                                             autoLoad: autoLoad)
        }
        #expect(choose(true, autoLoad: false) == nil)
        #expect(prefs.object(forKey: FirstLaunchPolicy.evaluatedKey) == nil)
        #expect(choose(true) == .onDevice)
        #expect(prefs.bool(forKey: FirstLaunchPolicy.evaluatedKey))
        // After an explicit disconnect, even available hardware must not
        // silently re-enable a provider on the next launch.
        #expect(choose(true) == nil)
        let local = LocalAPIEndpoint("http://127.0.0.1:1234/v1")
        #expect(choose(true, saved: local) == local)
        #expect(choose(false, saved: .onDevice) == .onDevice)
        prefs.removeObject(forKey: FirstLaunchPolicy.evaluatedKey)
        #expect(choose(false) == nil)
        #expect(choose(true) == nil) // becoming available still needs owner choice
        prefs.removeObject(forKey: FirstLaunchPolicy.evaluatedKey)
        #expect(choose(true, savedCredential: true) == nil)
        prefs.removeObject(forKey: FirstLaunchPolicy.evaluatedKey)
        #expect(choose(true, suspended: true) == nil)
    }

    @Test func existingDamagedOrRedirectedDataNeverQualifiesAsFresh() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        let library = base.appendingPathComponent("Library")
        let workspace = library.appendingPathComponent("Workspace")
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        try Data().write(to: library.appendingPathComponent(".library.lock"))
        try Data().write(to: workspace.appendingPathComponent(".schedule.json.lock"))
        #expect(FirstLaunchPolicy.freshLibrary(library))
        let corrupt = workspace.appendingPathComponent("chats.json")
        try Data([0xff]).write(to: corrupt)
        #expect(!FirstLaunchPolicy.freshLibrary(library))
        #expect(try Data(contentsOf: corrupt) == Data([0xff]))
        try fm.removeItem(at: corrupt)
        let outside = base.appendingPathComponent("Outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: library.appendingPathComponent("sessions"), withDestinationURL: outside)
        #expect(!FirstLaunchPolicy.freshLibrary(library))
        let link = base.appendingPathComponent("LinkedLibrary")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(!FirstLaunchPolicy.freshLibrary(link))
        #expect(!FirstLaunchPolicy.freshLibrary(base.appendingPathComponent("Missing")))
        #expect(try fm.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    @Test func actualFreshTemporaryProfileHasNoSilentCloudOrKeychainRouteAndOfflineToolsRemainAccessible() async throws {
        let suite = "first-provider-integration-" + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { prefs.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: base) }
        let locations = LibraryLocations(base: base, preferences: prefs, temporary: true)
        let launch = LibraryLaunch(locations)
        let model = try #require(launch.model)
        let available = AppleOnDevice.available
        if available {
            for _ in 0..<100 where model.models.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
            #expect(model.endpoint == .onDevice)
            #expect(model.selectedModel == AppleOnDevice.modelID)
        } else {
            #expect(model.endpoint == nil && !model.canUseEndpoint)
        }
        #expect(!model.hasAPIKey && model.keyFile == nil && model.credentialIssue == nil)
        #expect(model.accounts.connections.isEmpty && !model.accounts.registered)
        #expect(model.plugins.enabled.isEmpty)
        #expect(prefs.bool(forKey: FirstLaunchPolicy.evaluatedKey))
        // Unconfigured workspaces can still navigate to model-free tools.
        let router = WorkspaceRouter()
        router.open(.artifacts, model: model)
        #expect(router.page == .artifacts)
        router.open(.code, model: model)
        #expect(router.page == .code)
        router.open(.scratch, model: model)
        #expect(router.page == .scratch)
    }

    @Test func availabilityMessagesExplainRealRequirementsWithoutCloudPromises() {
        #expect(FirstConnectionAvailability.ready.explanation.contains("No server, API key or paid cloud route"))
        #expect(FirstConnectionAvailability.needsOS.explanation.contains("macOS 26"))
        #expect(FirstConnectionAvailability.needsDevice.explanation.contains("not eligible"))
        #expect(FirstConnectionAvailability.needsEnablement.explanation.contains("System Settings"))
        #expect(FirstConnectionAvailability.needsAssets.explanation.contains("isn’t ready"))
        #expect(LocalServerPreset.allCases.allSatisfy { LocalAPIEndpoint($0.address) != nil })
    }

    @Test func readinessDoesNotClaimModelOrWorkspaceReadyWhenPrerequisitesAreMissing() {
        func readiness(_ endpoint: LocalAPIEndpoint?, connected: Bool, selected: Bool,
                       checking: Bool = false, credentialIssue: Bool = false,
                       appleAvailable: Bool = true, workspaceIssue: Bool = false) -> WorkspaceReadiness {
            WorkspaceReadiness(endpoint: endpoint, connected: connected, selectedModelAvailable: selected,
                               checking: checking, credentialIssue: credentialIssue,
                               appleAvailable: appleAvailable, workspaceNeedsAttention: workspaceIssue)
        }
        let local = LocalAPIEndpoint("http://127.0.0.1:1234/v1")
        #expect(readiness(.onDevice, connected: true, selected: true).model == .localReady)
        #expect(readiness(.onDevice, connected: true, selected: true).headline == "Ready on this Mac")
        #expect(readiness(.onDevice, connected: true, selected: true, appleAvailable: false).model == .unavailable)
        #expect(readiness(local, connected: true, selected: true).model == .serverSelected)
        #expect(readiness(local, connected: false, selected: true).model == .unavailable)
        #expect(readiness(local, connected: true, selected: false).model == .needsModel)
        #expect(readiness(local, connected: true, selected: true, checking: true).model == .checking)
        #expect(readiness(local, connected: true, selected: true, credentialIssue: true).model == .credentialBlocked)
        #expect(readiness(nil, connected: false, selected: false).headline == "Workspace tools and setup")
        #expect(readiness(.onDevice, connected: true, selected: true, workspaceIssue: true).headline == "Workspace setup and recovery")
    }


    @Test func guidePrioritizesExplicitExistingRouteAndNeverSuggestsPaidFallback() {
        let local = LocalAPIEndpoint("http://127.0.0.1:1234/v1")
        let available = ConnectionGuide(endpoint: nil, availability: .ready, credentialIssue: false)
        #expect(available.primary == .apple && available.button == "Use Apple Intelligence")
        let unsupported = ConnectionGuide(endpoint: nil, availability: .needsDevice, credentialIssue: false)
        #expect(unsupported.primary == .localSettings && unsupported.heading == "Connect a local model")
        let saved = ConnectionGuide(endpoint: local, availability: .ready, credentialIssue: false)
        #expect(saved.primary == .retryServer && saved.button == "Retry connection")
        let credential = ConnectionGuide(endpoint: local, availability: .ready, credentialIssue: true)
        #expect(credential.primary == .localSettings && credential.button == "Review settings")
        let apple = ConnectionGuide(endpoint: .onDevice, availability: .ready, credentialIssue: false)
        #expect(apple.primary == .apple && apple.button == "Reconnect Apple")
    }

}
