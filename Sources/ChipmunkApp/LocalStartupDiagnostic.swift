import SwiftUI
import AppKit
import Foundation
import ChipmunkCore

/// An explicit synthetic local-route check. It can reach only a loopback
/// fixture whose randomly generated challenge matches the supplied token;
/// it never uses saved credentials, projects, or a production library.
struct LocalStartupDiagnosticView: View {
    let locations: LibraryLocations
    let model: ChatViewModel?
    let port: UInt16
    let token: String
    @State private var started = false
    @State private var caption = "Checking the local model startup…"

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "desktopcomputer").font(.system(size: 34))
            Text(caption).font(.headline)
            Text("Synthetic model catalog, streaming and saved history. No real account or model is used.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            ProgressView()
        }.padding(30).frame(minWidth: 420, minHeight: 220)
        .task {
            guard !started else { return }
            started = true
            let report = await LocalStartupDiagnostic.run(locations: locations, model: model, port: port, token: token)
            caption = report.passed ? "Local model startup verified" : "Local model startup did not pass"
            if let data = try? JSONEncoder().encode(report) {
                var line = Data("CHIPMUNK_LOCAL_STARTUP_DIAGNOSTIC:".utf8)
                line.append(data); line.append(10)
                try? FileHandle.standardOutput.write(contentsOf: line)
            }
            NSApplication.shared.terminate(nil)
        }
    }
}

@MainActor
enum LocalStartupDiagnostic {
    struct Report: Codable {
        var safeProfile = false, initialCatalog = false, streamSaved = false,
            modelMissingBlocked = false, emptyBlocked = false, malformedBlocked = false,
            restoration = false, reopenedHistory = false, usageReceipt = false, passed = false
        var issue: String?
    }

    static func validToken(_ value: String) -> Bool {
        value.utf8.count == 32 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func run(locations: LibraryLocations, model: ChatViewModel?, port: UInt16, token: String) async -> Report {
        var report = Report()
        guard locations.isTemporary, port > 0, validToken(token) else { return report }
        let base = "http://127.0.0.1:\(port)/\(token)"
        guard let endpoint = LocalAPIEndpoint(base + "/v1") else { return report }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 10
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0]
        let network = URLSession(configuration: config, delegate: PluginHTTP.NoRedirects(), delegateQueue: nil)
        defer { network.invalidateAndCancel() }

        func control(_ phase: String) async -> Bool {
            guard let url = URL(string: base + "/fixture/" + phase) else { return false }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            guard let (data, response) = try? await network.data(for: request),
                  let http = response as? HTTPURLResponse,
                  http.statusCode == 200, http.url == url else { return false }
            return data == Data(("chipmunk-fixture:" + token + ":" + phase).utf8)
        }

        let router = WorkspaceRouter()
        guard let working = model, await control("normal") else { report.issue = "Fixture challenge unavailable."; return report }
        router.open(.code, model: working)
        report.safeProfile = working.endpoint == nil && !working.hasAPIKey && working.keyFile == nil &&
            working.accounts.connections.isEmpty && working.plugins.enabled.isEmpty && router.page == .code
        guard report.safeProfile else { report.issue = "The temporary profile was not clean."; return report }

        await working.applyEndpoint(endpoint, session: network)
        report.initialCatalog = working.canUseEndpoint && working.models.map(\.name) == ["fixture-a", "fixture-b"] &&
            working.selectedModel == "fixture-a"
        guard report.initialCatalog else { report.issue = "Initial catalog mismatch."; return report }
        working.selectedModel = "fixture-b"
        guard working.send("synthetic startup check") else { report.issue = "Could not start fixture stream."; return report }
        for _ in 0..<300 where working.isGenerating {
            try? await Task.sleep(for: .milliseconds(30))
        }
        guard !working.isGenerating, let saved = working.current, saved.model == "fixture-b" else {
            report.issue = "Fixture stream did not complete."; return report
        }
        report.streamSaved = saved.messages.count == 2 && saved.messages[0].content == "synthetic startup check" &&
            saved.messages[1].content == "local fixture reply" && saved.messages[1].state == .complete
        let id = saved.id
        guard report.streamSaved else { report.issue = "Fixture reply was not saved."; return report }

        guard await control("missing") else { return report }
        await working.refreshConnection()
        report.modelMissingBlocked = working.selectedModel == "fixture-b" && !working.canUseEndpoint &&
            !working.send("must not dispatch missing selection")
        guard await control("empty") else { return report }
        await working.refreshConnection()
        report.emptyBlocked = working.selectedModel == "fixture-b" && working.models.isEmpty && !working.canUseEndpoint &&
            !working.send("must not dispatch empty catalog")
        guard await control("malformed") else { return report }
        await working.refreshConnection()
        report.malformedBlocked = working.selectedModel == "fixture-b" && !working.connection.isConnected &&
            !working.send("must not dispatch malformed catalog")
        guard await control("normal") else { return report }
        await working.refreshConnection()
        report.restoration = working.selectedModel == "fixture-b" && working.canUseEndpoint
        // Reopen through the actual library factory. No generation starts.
        let reopened = locations.makeModel(autoLoad: false)
        await reopened.loadAll()
        if reopened.current?.id != id { await reopened.openSession(id: id) }
        report.reopenedHistory = reopened.endpoint == endpoint && reopened.selectedModel == "fixture-b" &&
            reopened.current?.id == id && reopened.current?.messages.map(\.content) == ["synthetic startup check", "local fixture reply"] &&
            reopened.current?.messages.last?.state == .complete
        let usage = reopened.usage.snapshot()
        report.usageReceipt = usage.day.requests == 1 && usage.day.completed == 1 &&
            usage.day.knownInputTokens == 14 && usage.day.knownOutputTokens == 3 &&
            usage.day.unknownInputRequests == 0 && usage.day.unknownOutputRequests == 0 &&
            usage.routes.first(where: { $0.route == .local })?.day.requests == 1
        report.passed = report.safeProfile && report.initialCatalog && report.streamSaved && report.modelMissingBlocked &&
            report.emptyBlocked && report.malformedBlocked && report.restoration && report.reopenedHistory && report.usageReceipt
        return report
    }
}
