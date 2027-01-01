import Foundation
import Testing
@testable import ChipmunkApp
@testable import ChipmunkCore

private final class CatalogSelectionStub: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [String: (Int, String)] = [:]
    nonisolated(unsafe) private static var nonGet = 0
    static func set(_ id: String, _ body: String, status: Int = 200) {
        lock.lock(); defer { lock.unlock() }; replies[id] = (status, body)
    }
    static func remove(_ id: String) { lock.lock(); defer { lock.unlock() }; replies.removeValue(forKey: id) }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let id = url.path.split(separator: "/").first.map(String.init) else { return }
        Self.lock.lock()
        let reply = Self.replies[id]; if request.httpMethod != "GET" { Self.nonGet += 1 }
        Self.lock.unlock()
        guard let (status, body) = reply, request.httpMethod == "GET" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type":"application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
struct LocalCatalogSelectionTests {
    @Test func realConnectorAndDiscoveryAgreeAndNeverSilentlySubstituteMissingModel() async throws {
        let id = UUID().uuidString, preferenceName = "CatalogSelection." + id
        let prefs = try #require(UserDefaults(suiteName: preferenceName))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        let store = SessionStore(directory: folder)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CatalogSelectionStub.self]
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel(); CatalogSelectionStub.remove(id)
            prefs.removePersistentDomain(forName: preferenceName)
            try? FileManager.default.removeItem(at: folder)
        }
        let endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/" + id))
        CatalogSelectionStub.set(id, #"{"models":[{"name":"first"},{"slug":"second"}]}"#)
        let model = ChatViewModel(store: store, preferences: prefs, autoLoad: false)
        await model.applyEndpoint(endpoint, session: session)
        #expect(model.models.map(\.name) == ["first","second"] && model.selectedModel == "first")
        #expect(model.canUseEndpoint)
        model.selectedModel = "second"
        CatalogSelectionStub.set(id, #"{"data":[{"id":"first"}]}"#)
        await model.refreshConnection()
        #expect(model.connection.isConnected && model.selectedModel == "second")
        #expect(!model.canUseEndpoint && model.localCatalogMessage?.contains("Choose another") == true)
        #expect(!model.send("Must not silently use first"))
        let reopened = ChatViewModel(store: store, preferences: prefs, autoLoad: false)
        #expect(reopened.selectedModel == "second")
        CatalogSelectionStub.set(id, #"{"data":[]}"#)
        await model.refreshConnection()
        #expect(model.connection.isConnected && model.models.isEmpty && model.selectedModel == "second")
        #expect(model.localCatalogMessage?.contains("empty") == true)
        CatalogSelectionStub.set(id, #"{"models":[{"slug":"vector","type":"embedding"}]}"#)
        await model.refreshConnection()
        #expect(model.connection.isConnected && model.localCatalogMessage?.contains("non-chat") == true)
        CatalogSelectionStub.set(id, #"{"data":[{"id":""}]}"#)
        await model.refreshConnection()
        #expect(!model.connection.isConnected && model.selectedModel == "second")
        CatalogSelectionStub.set(id, #"{"models":[{"name":"first"},{"slug":"second"}]}"#)
        await model.refreshConnection()
        #expect(model.canUseEndpoint && model.selectedModel == "second" && model.localCatalogMessage == nil)
        let saved = try await store.create(title: "Prior model", model: "unavailable-model")
        await model.openSession(id: saved.id)
        #expect(model.selectedModel == "unavailable-model" && !model.canUseEndpoint)
        model.selectedModel = "first"
        #expect(model.canUseEndpoint && model.localCatalogMessage == nil)
    }

    @Test func discoveryAndConnectorParserHaveIdenticalUsableCount() throws {
        let url = try #require(LocalServerDiscovery.request(.ollama).url)
        for raw in [
            #"{"models":[{"name":"named"},{"slug":"slugged"},{"id":"vector","type":"embedding"}]}"#,
            #"{"data":[{"id":"a"},{"id":"a"}]}"#
        ] {
            let data = Data(raw.utf8), expected = try LocalModelCatalog(data: data)
            #expect(LocalServerDiscovery.evaluate(.init(status: 200, data: data, url: url), for: url) == .catalog(expected.models.count))
        }
        let data = Data(#"{"data":[{"id":"vector","type":"embedding"}]}"#.utf8)
        #expect(LocalServerDiscovery.evaluate(.init(status: 200, data: data, url: url), for: url) == .nonChatOnly)
    }
}
