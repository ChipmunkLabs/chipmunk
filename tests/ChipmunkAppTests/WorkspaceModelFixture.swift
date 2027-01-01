import Foundation
import Testing
@testable import ChipmunkApp
import ChipmunkCore

/// Exercise model discovery and streaming through the real local client.
/// Encode only facts about the request. No global response queue to race.
private final class WorkspaceProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, request.value(forHTTPHeaderField: "Authorization") == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let body: String
        switch (request.httpMethod, url.path) {
        case ("GET", "/v1/models"):
            body = #"{"data":[{"id":"first"},{"id":"second"}]}"#
        case ("POST", "/v1/chat/completions"):
            let stream = request.httpBody.map(InputStream.init(data:)) ?? request.httpBodyStream
            stream?.open()
            defer { stream?.close() }
            let object = stream.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let messages = object?["messages"] as? [[String: String]] ?? []
            let system = messages.first?["content"] ?? ""
            let prompt = messages.last?["content"] ?? ""
            let context = messages.filter { $0["role"] != "system" }.compactMap { $0["content"] }.joined()
            let model = object?["model"] as? String ?? ""
            var tags = [model]
            if system.contains("fixture-note-sentinel") { tags.append("saw-notes") }
            if system.contains("project-brief-fixture-alpha") { tags.append("saw-brief-a") }
            if system.contains("project-brief-fixture-beta") { tags.append("saw-brief-b") }
            if context.contains("project-brief-fixture-alpha") || context.contains("project-brief-fixture-beta") { tags.append("brief-in-transcript") }
            if context.contains("fixture-note-sentinel") { tags.append("notes-in-transcript") }
            if system.contains("Scout") { tags.append("diagnosis") }
            if system.contains("Sage") { tags.append("verification") }
            if prompt.contains("diagnosis") { tags.append("received-handoff") }
            if context.contains("private-plan") { tags.append("saw-private") }
            if context.contains("regular-task") { tags.append("saw-chat") }
            if prompt.contains("diff --git") { tags.append("has-diff") }
            if prompt.contains("Check edge cases") { tags.append("received-focus") }
            let success = model != "first" || !prompt.contains("break-stream")
            let reason = prompt.contains("fixture-output-limit") ? "length" :
                prompt.contains("fixture-content-filter") ? "content_filter" :
                prompt.contains("fixture-unsupported-finish") ? "tool_calls" : "stop"
            let finish = success ? "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"\(reason)\"}]}" : ""
            let visible = prompt.contains("fixture-empty-reply") ? " " : tags.joined(separator: " ")
            body = """
                data: {"choices":[{"delta":{"content":"\(visible)"}}]}

                \(finish)

                data: [DONE]

                """
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
struct WorkspaceModelFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let model: ChatViewModel
    let session: URLSession

    init(plugins: PluginLibrary? = nil, persistWorkspace: Bool = false) async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkspaceProtocol.self]
        session = URLSession(configuration: config)
        model = ChatViewModel(store: SessionStore(directory: directory.appendingPathComponent("sessions")),
                              miniChipsDirectory: directory.appendingPathComponent("team"),
                              workspaceDirectory: persistWorkspace ? directory.appendingPathComponent("workspace") : nil,
                              plugins: plugins, autoLoad: false)
        await model.applyEndpoint(LocalAPIEndpoint("http://localhost:1234/v1"), session: session)
    }

    func finish() async throws {
        for _ in 0..<500 where model.isGenerating { try await Task.sleep(nanoseconds: 5_000_000) }
        try #require(!model.isGenerating)
    }

    func cleanup() {
        session.invalidateAndCancel()
        try? FileManager.default.removeItem(at: directory)
    }
}
