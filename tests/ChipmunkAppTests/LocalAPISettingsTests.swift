import Foundation
import Testing
@testable import ChipmunkApp
@testable import ChipmunkCore

/// Serves just the two OpenAI-compatible routes. Unexpected methods, paths
/// and inherited authentication all fail the request.
private final class LocalAPIStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let expected: String? = request.url?.path.hasPrefix("/private/") == true ? "Bearer sample-token" : nil
        guard let url = request.url, request.value(forHTTPHeaderField: "Authorization") == expected else {
            client?.urlProtocol(self, didFailWithError: URLError(.userAuthenticationRequired))
            return
        }
        let body: String
        let status: Int
        switch (request.httpMethod, url.path) {
        case ("GET", "/api/v1/models"), ("GET", "/private/models"):
            status = 200
            body = #"{"data":[{"id":"local-chat"}]}"#
        case ("POST", "/api/v1/chat/completions"), ("POST", "/private/chat/completions"):
            status = 200
            body = """
            data: {"choices":[{"delta":{"content":"local reply"},"finish_reason":null}]}

            data: {"choices":[{"delta":{},"finish_reason":"stop"}]}

            data: [DONE]

            """
        case ("GET", "/effort/models"), ("GET", "/other/models"):
            status = 200
            body = """
            {"data":[
                {"id":"solver","reasoning_effort_levels":["low","medium","xhigh"],"default_reasoning_effort":"low"},
                {"id":"writer","supported_reasoning_levels":[{"effort":"high"},{"effort":"max"}]},
                {"id":"simple"}
            ]}
            """
        case ("POST", "/effort/chat/completions"):
            let stream = request.httpBody.map(InputStream.init(data:)) ?? request.httpBodyStream
            stream?.open()
            defer { stream?.close() }
            let object = stream.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let effort = object?["reasoning_effort"] as? String
            let valid = (object?["model"] as? String == "solver" && effort == "xhigh")
                || (object?["model"] as? String == "simple" && object?["reasoning_effort"] == nil)
            status = valid ? 200 : 400
            body = """
            data: {"choices":[{"delta":{"content":"verified"},"finish_reason":null}]}

            data: {"choices":[{"delta":{},"finish_reason":"stop"}]}

            data: [DONE]

            """
        case ("GET", "/locked/models"):
            status = 401
            body = "{}"
        default:
            status = 404
            body = "{}"
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

struct LocalAPISettingsTests {
    @MainActor
    @Test func noProviderLoadsHistoryAndSuggestionsOnlyEditTheDraft() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SessionStore(directory: directory)
        let saved = try await store.create(title: "Saved", model: "previous")
        let model = ChatViewModel(store: store, autoLoad: false)
        await model.loadAll()
        #expect(model.current?.id == saved.id)
        #expect(model.endpoint == nil)
        #expect(!model.canPickModel)
        #expect(!model.canUseEndpoint)
        #expect(model.models.isEmpty)
        #expect(model.selectedModel.isEmpty)
        #expect(model.errorNotice == nil)
        model.insertSuggestion("Help me write tests.")
        #expect(model.draftPrompt == "Help me write tests.")
        #expect(model.composerFocusRequest == 1)
        model.insertSuggestion("Help me write tests.")
        #expect(model.draftPrompt == "Help me write tests.")
        model.draftPrompt = "User draft"
        model.insertSuggestion("Find a TODO.")
        #expect(model.draftPrompt == "User draft\n\nFind a TODO.")
        model.sendDraft()
        #expect(!model.isStreaming)
        #expect(model.draftPrompt == "User draft\n\nFind a TODO.")
        #expect(try await store.load(id: saved.id).messages.isEmpty)
    }

    @MainActor
    @Test func effortFollowsModelAndRequestAndNeverLeaksToAnotherProvider() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LocalAPIStub.self]
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: dir)
        }
        let model = ChatViewModel(store: SessionStore(directory: dir), autoLoad: false)
        await model.applyEndpoint(LocalAPIEndpoint("http://localhost:1234/effort"), session: session)
        #expect(model.selectedEffort == "low")
        model.selectEffort("xhigh")
        model.selectedModel = "writer"
        #expect(model.selectedEffort == "high")
        model.selectEffort("max")
        model.selectEffort("medium")
        #expect(model.selectedEffort == "max")
        model.selectedModel = "solver"
        #expect(model.selectedEffort == "xhigh")
        for id in ["solver", "simple"] {
            model.selectedModel = id
            if id == "simple" { #expect(model.selectedEffort == nil) }
            #expect(model.send("Verify \(id)"))
            for _ in 0..<300 where model.isStreaming {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            #expect(model.current?.messages.last?.state == .complete)
            #expect(model.current?.messages.last?.content == "verified")
        }
        await model.applyEndpoint(LocalAPIEndpoint("http://localhost:1234/other"), session: session)
        #expect(model.selectedEffort == "low")
    }

    @Test func catalogEffortMetadataOverridesFallbackAndHonorsExplicitDisable() {
        let info = ModelInfo(catalogEntry: [
            "id": "solver", "reasoning_options": ["type": "effort", "values": ["low", "low", "high"], "default": "high"]
        ])
        #expect(info?.effortLevels == ["low", "high"])
        #expect(info?.defaultEffort == "high")
        #expect(ModelInfo(catalogEntry: ["id": "gpt-oss:20b"])?.effortLevels == ["low", "medium", "high"])
        #expect(ModelInfo(catalogEntry: ["id": "gpt-oss:20b", "reasoning_efforts": []])?.effortLevels == [])
        #expect(ModelInfo(catalogEntry: ["id": "gpt-oss:20b", "supports_reasoning_effort": false])?.defaultEffort == nil)
        #expect(ModelInfo(catalogEntry: ["id": "alias-reasoning"])?.defaultEffort == nil)
        #expect(ModelInfo(catalogEntry: ["id": "fixed", "reasoning_efforts": ["high"]])?.defaultEffort == "high")
    }

    @Test func normalizesLocalRoots() {
        #expect(LocalAPIEndpoint(" http://localhost:1234/ ")?.url.absoluteString == "http://localhost:1234/v1")
        #expect(LocalAPIEndpoint("http://127.0.0.1:8000/api/v1/")?.url.path == "/api/v1")
        #expect(LocalAPIEndpoint("https://[::1]:443/v1")?.url.absoluteString == "https://[::1]:443/v1")
    }

    @Test(arguments: [
        "", "localhost:8000", "ftp://localhost", "https://example.org", "http://192.168.1.10",
        "http://localhost.example.org", "http://127.0.0.1@other.example",
        "http://user:pass@localhost", "http://localhost:0", "http://localhost:65536",
        "http://localhost/v1/models", "http://localhost/v1/chat/completions",
        "http://localhost?key=private", "http://localhost/#fragment", "http://localhost/../v1"
    ])
    func rejectsInvalidBaseURLs(_ input: String) {
        #expect(LocalAPIEndpoint(input) == nil)
    }

    @MainActor
    @Test func customProviderDiscoversStreamsAndRestoresWithoutOMLX() async throws {
        let name = "SettingsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LocalAPIStub.self]
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = SessionStore(directory: directory)
        let previous = try await store.create(title: "Example", model: "another-server")
        let model = ChatViewModel(store: store, preferences: defaults, autoLoad: false)
        model.models = [ModelInfo(name: "automatic")]
        #expect(!model.canPickModel)
        let custom = try #require(LocalAPIEndpoint("http://localhost:1234/api/v1"))
        await model.applyEndpoint(custom, session: session)
        #expect(model.canPickModel)
        #expect(model.connection == .connected(model: "local-chat"))
        #expect(model.models.map(\.name) == ["local-chat"])
        await model.openSession(id: previous.id)
        // A conversation with an unlisted model cannot silently use the
        // server's first model; the owner explicitly chooses a new one.
        #expect(model.selectedModel == "another-server" && !model.canUseEndpoint)
        #expect(!model.send("Do not substitute a model"))
        model.selectedModel = "local-chat"
        #expect(model.send("Hello"))
        #expect(!model.canPickModel)
        let locked = try #require(LocalAPIEndpoint("http://localhost:1234/locked"))
        await model.applyEndpoint(locked, session: session)
        #expect(model.endpoint == custom)
        for _ in 0..<300 where model.isStreaming {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(!model.isStreaming)
        #expect(model.current?.messages.last?.content == "local reply")
        #expect(model.current?.messages.last?.state == .complete)
        let reopened = ChatViewModel(store: store, preferences: defaults, autoLoad: false)
        #expect(reopened.endpoint == custom)
        #expect(reopened.canPickModel)
        await model.applyEndpoint(locked, session: session)
        #expect(model.connection == .unavailable)
        #expect(model.models.isEmpty)
        #expect(model.selectedModel.isEmpty)
        #expect(model.errorNotice?.message.contains("API key") == true)
        model.draftPrompt = "Keep this draft"
        model.sendDraft()
        #expect(model.draftPrompt == "Keep this draft")
        await model.applyEndpoint(nil)
        #expect(!model.canPickModel)
        #expect(!model.canUseEndpoint)
        #expect(model.errorNotice == nil)
        let disconnected = ChatViewModel(store: store, preferences: defaults, autoLoad: false)
        #expect(disconnected.endpoint == nil)
        #expect(!disconnected.canUseEndpoint)
    }

    @MainActor
    @Test func explicitTokenIsUsedForBothRoutesAndNeverCarriedAcrossEndpoints() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LocalAPIStub.self]
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: dir)
        }
        let model = ChatViewModel(store: SessionStore(directory: dir), autoLoad: false)
        let endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/private"))
        await model.applyEndpoint(endpoint, apiKey: "sample-token", session: session)
        #expect(model.selectedModel == "local-chat")
        #expect(model.hasAPIKey && model.keyFile == nil)
        #expect(model.send("Hello"))
        for _ in 0..<300 where model.isStreaming { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(model.current?.messages.last?.content == "local reply")
        await model.applyEndpoint(endpoint, apiKey: "bad\r\nvalue", session: session)
        #expect(model.credentialIssue != nil)
        #expect(model.hasAPIKey)
        await model.applyEndpoint(LocalAPIEndpoint("http://localhost:1234/api/v1"), session: session)
        #expect(!model.hasAPIKey)
        #expect(model.selectedModel == "local-chat")
    }

    @MainActor
    @Test func customLocationIsEncryptedAndFullResetOnlyDeletesOwnedData() async throws {
        let suite = "ResetTests.\(UUID().uuidString)"
        let prefs = try #require(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let sessions = root.appendingPathComponent("sessions")
        let project = root.appendingPathComponent("user-project")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LocalAPIStub.self]
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel()
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let manager = FileManager.default
        try manager.createDirectory(at: project, withIntermediateDirectories: true)
        let unrelated = project.appendingPathComponent("Notes.txt")
        try Data("keep".utf8).write(to: unrelated)
        let keys = TestWrappingKeys()
        let credentials = LocalCredentials(keys: keys)
        let store = SessionStore(directory: sessions)
        let model = ChatViewModel(store: store, preferences: prefs, credentials: credentials, autoLoad: false)
        let id = model.projects.create("Test", folder: .local(path: project.path))
        await model.newSession(in: id)
        let chat = try #require(model.current)
        _ = try await store.appendUserMessage(to: chat, content: "testing reset")
        let original = sessions.appendingPathComponent("\(chat.id).json")
        let rollback = sessions.appendingPathComponent(".\(chat.id).rollback-\(UUID().uuidString)")
        try manager.copyItem(at: original, to: rollback)
        let userFile = sessions.appendingPathComponent("\(UUID().uuidString).json")
        try Data("{}".utf8).write(to: userFile)
        let symlink = sessions.appendingPathComponent("\(UUID().uuidString).json")
        try manager.createSymbolicLink(at: symlink, withDestinationURL: unrelated)
        let endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/private"))
        await model.applyEndpoint(endpoint, apiKey: "sample-token", saveIn: project, session: session)
        let file = try #require(model.keyFile)
        #expect(file.directory.path == project.resolvingSymlinksInPath().path)
        #expect(try Data(contentsOf: file.url).range(of: Data("sample-token".utf8)) == nil)
        #expect(try manager.attributesOfItem(atPath: file.url.path)[.posixPermissions] as? Int == 0o600)
        #expect(try await credentials.load(file, for: endpoint) == "sample-token")
        let wrong = try #require(LocalAPIEndpoint("http://localhost:1234/api/v1"))
        await #expect(throws: CredentialError.self) { try await credentials.load(file, for: wrong) }
        let reopened = ChatViewModel(store: store, preferences: prefs, credentials: credentials, autoLoad: false)
        #expect(reopened.keyFile == file)
        #expect(reopened.hasAPIKey)
        await reopened.refreshConnection(session: session)
        #expect(reopened.canPickModel && reopened.canUseEndpoint)
        #expect(reopened.selectedModel == "local-chat")
        #expect(reopened.credentialIssue == nil)
        if AppleOnDevice.available {
            await reopened.chooseAppleModel()
            #expect(reopened.endpoint == .onDevice && reopened.keyFile == nil && !reopened.hasAPIKey)
            #expect(reopened.savedLocalEndpoint == endpoint)
            #expect(try await credentials.load(file, for: endpoint) == "sample-token")
            let appleRestart = ChatViewModel(store: store, preferences: prefs, credentials: credentials, autoLoad: false)
            #expect(appleRestart.endpoint == .onDevice && appleRestart.keyFile == nil)
            #expect(appleRestart.savedLocalEndpoint == endpoint)
            await appleRestart.chooseSavedLocalProvider(session: session)
            #expect(appleRestart.endpoint == endpoint && appleRestart.keyFile == file && appleRestart.hasAPIKey)
            #expect(appleRestart.selectedModel == "local-chat")
            await reopened.chooseSavedLocalProvider(session: session)
            #expect(reopened.keyFile == file && reopened.endpoint == endpoint)
        }
        prefs.set("Dark", forKey: "appearance")
        prefs.set("Cursor", forKey: "accentTheme")
        prefs.set(WorkspaceLogo.halloween.rawValue, forKey: WorkspaceLogo.manualKey)
        prefs.set(true, forKey: WorkspaceLogo.automaticKey)
        prefs.set("keep", forKey: "unrelated")
        reopened.draftPrompt = "Draft"
        try await reopened.fullReset()
        #expect(reopened.endpoint == nil && !reopened.canPickModel)
        #expect(!reopened.hasAPIKey && reopened.keyFile == nil)
        #expect(reopened.draftPrompt.isEmpty && reopened.current == nil && reopened.sessions.isEmpty)
        #expect(reopened.projects.folders.isEmpty)
        #expect(!manager.fileExists(atPath: file.url.path))
        #expect(keys.isEmpty)
        #expect(!manager.fileExists(atPath: sessions.appendingPathComponent("\(chat.id).json").path))
        #expect(!manager.fileExists(atPath: rollback.path))
        #expect(try String(contentsOf: unrelated) == "keep")
        #expect(try String(contentsOf: userFile) == "{}")
        #expect(manager.fileExists(atPath: symlink.path))
        #expect(prefs.persistentDomain(forName: suite)?.keys.sorted() == ["unrelated"])
    }

    @Test func damagedFilesFailClosedAndReplacementsArePreserved() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let keys = TestWrappingKeys()
        let credentials = LocalCredentials(keys: keys)
        let endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/private"))
        let file = try await credentials.save("test", for: endpoint, in: dir)
        try Data("unrelated".utf8).write(to: file.url)
        await #expect(throws: CredentialError.self) { try await credentials.load(file, for: endpoint) }
        try await credentials.forget(file)
        #expect(keys.isEmpty)
        #expect(try String(contentsOf: file.url) == "unrelated")
    }
}

/// Accessed only through one LocalCredentials actor per test. Tests never
/// read, alter, or prompt for login Keychain items.
private final class TestWrappingKeys: WrappingKeyStore, @unchecked Sendable {
    private var storage: [UUID: Data] = [:]
    var isEmpty: Bool { storage.isEmpty }
    func put(_ key: Data, id: UUID) { storage[id] = key }
    func get(_ id: UUID) throws -> Data {
        guard let key = storage[id] else { throw CredentialError.keychain }
        return key
    }
    func remove(_ id: UUID) { storage[id] = nil }
}
