import Foundation
import SwiftUI
import ChipmunkCore

/// Checks only three known IPv4 loopback catalog endpoints on an explicit
/// click. This is not a port scan, identity attestation, generation test or
/// startup request. No keys, cookies, prompts or model downloads are used.
enum LocalServerDiscovery {
    enum State: Equatable, Sendable {
        case catalog(Int), empty, nonChatOnly, authRequired, denied, unsupported, limited, unavailable, redirect

        var title: String {
            switch self {
            case .catalog(let count): return "\(count) catalog entries"
            case .empty: return "Catalog has no models"
            case .nonChatOnly: return "Catalog has no advertised chat models"
            case .authRequired: return "API key required"
            case .denied: return "Access denied"
            case .unsupported: return "Model list not recognized"
            case .limited: return "Catalog temporarily limited"
            case .unavailable: return "No usable response"
            case .redirect: return "Redirect refused"
            }
        }
        var canSelect: Bool {
            switch self { case .catalog, .empty, .nonChatOnly, .authRequired, .denied: return true; default: return false }
        }
        var ready: Bool { if case .catalog = self { return true }; return false }
        var symbol: String {
            if ready { return "checkmark.circle.fill" }
            switch self {
            case .authRequired, .denied: return "lock"
            case .empty, .nonChatOnly: return "tray"
            default: return "exclamationmark.circle"
            }
        }
    }

    struct Item: Identifiable, Equatable, Sendable {
        let presetName: String
        let address: String
        let state: State
        var id: String { address }
    }

    struct Reply: Sendable {
        let status: Int
        let data: Data
        let url: URL?
    }
    typealias Probe = @Sendable (URLRequest) async throws -> Reply
    static let limit = LocalModelCatalog.maxBytes

    static func request(_ preset: LocalServerPreset) -> URLRequest {
        let endpoint = URL(string: preset.address + "/models")!
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    static func evaluate(_ reply: Reply, for expected: URL) -> State {
        guard reply.url == expected else { return .redirect }
        switch reply.status {
        case 300...399: return .redirect
        case 401: return .authRequired
        case 403: return .denied
        case 429: return .limited
        case 404, 405: return .unsupported
        case 200: break
        default: return .unavailable
        }
        guard let catalog = try? LocalModelCatalog(data: reply.data) else { return .unsupported }
        switch catalog.kind {
        case .usable: return .catalog(catalog.models.count)
        case .empty: return .empty
        case .nonChatOnly: return .nonChatOnly
        }
    }

    static func scan(probe: @escaping Probe = transport) async -> [Item] {
        await withTaskGroup(of: (Int, Item).self) { group in
            for (index, preset) in LocalServerPreset.allCases.enumerated() {
                let request = request(preset), name = preset.rawValue, address = preset.address
                group.addTask {
                    let state: State
                    do {
                        let reply = try await probe(request)
                        try Task.checkCancellation()
                        state = evaluate(reply, for: request.url!)
                    } catch { state = .unavailable }
                    return (index, Item(presetName: name, address: address, state: state))
                }
            }
            var results: [(Int, Item)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    @Sendable static func transport(_ request: URLRequest) async throws -> Reply {
        // Only the fixed requests above are admitted, even if a future caller
        // tries to pass an arbitrary URL or Authorization header.
        guard request.httpMethod == "GET", request.httpBody == nil, request.httpBodyStream == nil,
              request.value(forHTTPHeaderField: "Authorization") == nil,
              request.value(forHTTPHeaderField: "Cookie") == nil,
              LocalServerPreset.allCases.contains(where: { Self.request($0).url == request.url }) else {
            throw URLError(.badURL)
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil; config.urlCache = nil
        config.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0, "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0]
        config.timeoutIntervalForRequest = 3; config.timeoutIntervalForResource = 4
        let session = URLSession(configuration: config, delegate: PluginHTTP.NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode != 200 { return Reply(status: http.statusCode, data: Data(), url: http.url) }
        guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return Reply(status: http.statusCode, data: data, url: http.url)
    }
}

struct LocalServerDiscoveryView: View {
    let selectionLabel: (LocalServerDiscovery.Item) -> String
    let select: (LocalServerDiscovery.Item) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var results: [LocalServerDiscovery.Item] = []
    @State private var task: Task<Void, Never>?
    @State private var ticket: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            SheetHeading(icon: "server.rack", title: "Find running local servers",
                         detail: "Check three common model-catalog addresses")
            Text("This checks only oMLX, Ollama and LM Studio’s common loopback ports on this Mac. No API key, prompt, account or model download is used. A catalog response does not prove server identity, chat compatibility or on-device inference.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if results.isEmpty {
                ForEach(LocalServerPreset.allCases, id: \.self) { preset in
                    HStack { Text(preset.rawValue).font(.callout.weight(.medium)); Spacer(); Text(verbatim: preset.address).font(.caption.monospaced()).foregroundStyle(Color.readableSecondary) }
                        .padding(9).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                }
            } else {
                ForEach(results) { result in
                    HStack(spacing: 10) {
                        Image(systemName: result.state.symbol)
                            .foregroundStyle(result.state.ready ? Color.green : Color.readableSecondary)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(result.presetName + " · " + result.state.title).font(.callout.weight(.medium))
                            Text(verbatim: result.address).font(.caption.monospaced()).foregroundStyle(Color.readableSecondary)
                        }
                        Spacer(minLength: 2)
                        if result.state.canSelect {
                            Button(selectionLabel(result)) { select(result); dismiss() }
                                .buttonStyle(ActionStyle(.secondary, compact: true))
                        }
                    }.padding(9).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                }
                Text("These are suggested port labels, not proof that the named app is running. If no server responded, start your own server or enter its configured address manually.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if task != nil { ProgressView().controlSize(.small) }
                Button(task == nil ? (results.isEmpty ? "Check local ports" : "Check again") : "Cancel check") {
                    if task != nil { cancel() } else { scan() }
                }.buttonStyle(ActionStyle(.primary))
            }
        }.padding(22).frame(width: 545)
            .onDisappear { cancel() }
    }

    private func scan() {
        results = []
        let id = UUID()
        ticket = id
        task = Task { @MainActor in
            let found = await LocalServerDiscovery.scan()
            guard ticket == id, !Task.isCancelled else { return }
            results = found; ticket = nil; task = nil
        }
    }
    private func cancel() { ticket = nil; task?.cancel(); task = nil }
}
