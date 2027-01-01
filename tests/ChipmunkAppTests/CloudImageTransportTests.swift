import ChipmunkCore
import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import ChipmunkApp

private final class ImageCloudFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        var status = 401
        var body = ""
        if url.host == "api.openai.com", request.value(forHTTPHeaderField: "Authorization") == "Bearer image-fixture" {
            if url.path == "/v1/models", request.httpMethod == "GET" {
                status = 200
                body = #"{"data":[{"id":"gpt-6.3-astra"}]}"#
            } else if url.path == "/v1/responses", request.httpMethod == "POST" {
                let source = request.httpBody.map(InputStream.init(data:)) ?? request.httpBodyStream
                source?.open()
                defer { source?.close() }
                let object = source.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                let input = object?["input"] as? [[String: Any]]
                let last = input?.last?["content"]
                let parts = last as? [[String: Any]]
                let image = parts?.first?["image_url"] as? String
                let header = "data:image/jpeg;base64,"
                var reply: String?
                if let image, image.hasPrefix(header), let bytes = Data(base64Encoded: String(image.dropFirst(header.count))),
                   let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                   let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil),
                   decoded.width == 80 && decoded.height == 48,
                   input?.count == 1, parts?.count == 2, parts?.last?["text"] as? String == "Image caption",
                   object?["store"] as? Bool == false {
                    reply = "Image fixture verified"
                } else if last as? String == "Earlier private text" || last as? String == "Later text only" {
                    if (input ?? []).allSatisfy({ $0["content"] is String }) { reply = "Text only fixture" }
                }
                if let reply {
                    status = 200
                    body = """
                    data: {"type":"response.output_text.delta","delta":"\(reply)"}

                    data: {"type":"response.completed","response":{"status":"completed","usage":{"input_tokens":20,"output_tokens":4}}}

                    """ + "\n"
                } else { status = 400 }
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: [
            "Content-Type": url.path == "/v1/models" ? "application/json" : "text/event-stream"
        ])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
struct CloudImageTransportTests {
    private func turn(_ provider: CloudProvider, model: String, image: CloudImageAttachment) -> CloudTurn {
        CloudTurn(provider: provider, model: model, connection: UUID(), chatID: nil, nextEvent: nil,
                  prompt: "Explain picture", context: [], instructions: "Answer", budget: 1024,
                  expires: Date.distantFuture, images: [image])
    }

    @Test func allFourFixedWireFormatsContainExactlyTheReviewedImageBytes() throws {
        let image = try CloudImageAttachment.normalize(CloudImageNormalizationTests.bitmap())
        for (provider, model) in [(CloudProvider.openAI, "gpt-6.3-astra"), (.grok, "grok-4.7")] {
            let proposal = turn(provider, model: model, image: image)
            let request = try CloudTransport.request(provider, token: "fixture", turn: proposal)
            #expect(request.url?.host == provider.host && request.url?.path == "/v1/responses")
            let rawBody = try #require(request.httpBody)
            let body = try #require(try JSONSerialization.jsonObject(with: rawBody) as? [String: Any])
            let input = try #require(body["input"] as? [[String: Any]])
            let parts = try #require(input.last?["content"] as? [[String: Any]])
            #expect(input.count == 1 && parts.count == 2)
            #expect(parts.first?["type"] as? String == "input_image")
            #expect(parts.first?["image_url"] as? String == image.dataURL)
            #expect(parts.last?["text"] as? String == "Explain picture")
            #expect(body["store"] as? Bool == false)
        }
        let claude = turn(.anthropic, model: "claude-opus-5-6", image: image)
        let claudeRequest = try CloudTransport.request(.anthropic, token: "fixture", turn: claude)
        #expect(claudeRequest.url?.path == "/v1/messages")
        let claudeRaw = try #require(claudeRequest.httpBody)
        let claudeBody = try #require(try JSONSerialization.jsonObject(with: claudeRaw) as? [String: Any])
        let claudeMessages = try #require(claudeBody["messages"] as? [[String: Any]])
        let claudeParts = try #require(claudeMessages.first?["content"] as? [[String: Any]])
        let claudeImage = try #require(claudeParts.first?["source"] as? [String: String])
        #expect(claudeParts.count == 2 && claudeImage["type"] == "base64")
        #expect(claudeImage["media_type"] == "image/jpeg" && claudeImage["data"] == image.base64)
        let gemini = turn(.gemini, model: "gemini-helium", image: image)
        let geminiRequest = try CloudTransport.request(.gemini, token: "fixture", turn: gemini)
        #expect(geminiRequest.url?.path == "/v1beta/models/gemini-helium:streamGenerateContent")
        let geminiRaw = try #require(geminiRequest.httpBody)
        let geminiBody = try #require(try JSONSerialization.jsonObject(with: geminiRaw) as? [String: Any])
        let geminiMessages = try #require(geminiBody["contents"] as? [[String: Any]])
        let geminiParts = try #require(geminiMessages.first?["parts"] as? [[String: Any]])
        let geminiImage = try #require(geminiParts.first?["inlineData"] as? [String: String])
        #expect(geminiParts.count == 2 && geminiImage["mimeType"] == "image/jpeg" && geminiImage["data"] == image.base64)
        #expect(geminiParts.last?["text"] as? String == "Explain picture")
        #expect(throws: CloudImageAttachment.Issue.unsupported) {
            _ = try turn(.plan, model: "gpt-6.3-astra", image: image).body()
        }
        #expect(throws: CloudImageAttachment.Issue.unsupported) {
            _ = try turn(.openAI, model: "custom-vision-alias", image: image).body()
        }
        #expect(throws: CloudIssue.denied) { _ = try CloudTransport.request(.grok, token: "fixture", turn: claude) }
    }

    @Test func realCloudConfirmationSendsOnceWithoutPersistingOrReusingImageData() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let options = URLSessionConfiguration.ephemeral
        options.protocolClasses = [ImageCloudFixture.self]
        let session = URLSession(configuration: options)
        defer { session.invalidateAndCancel() }
        let model = ChatViewModel(store: SessionStore(directory: dir), cloudSession: session, autoLoad: false)
        await model.accounts.connect(.openAI, key: "image-fixture")?.value
        #expect(model.accounts.connections[.openAI]?.models == ["gpt-6.3-astra"])
        model.draftPrompt = "Earlier private text"
        try model.confirmCloud(model.previewCloud(.openAI, modelID: "gpt-6.3-astra", include: [], budget: 1024))
        try await finish(model)
        let image = try CloudImageAttachment.normalize(CloudImageNormalizationTests.bitmap())
        model.draftPrompt = "Image caption"
        let proposal = try model.previewCloud(.openAI, modelID: "gpt-6.3-astra", include: [], budget: 1024, images: [image])
        #expect(proposal.imageBytes == image.bytes)
        try model.confirmCloud(proposal)
        try await finish(model)
        let saved = try #require(model.current)
        #expect(saved.messages.last?.content == "Image fixture verified")
        let prompt = try #require(saved.messages.dropLast().last)
        #expect(prompt.content == "Image caption" && prompt.reviewedImageCount == 1 && prompt.reviewedContext == true)
        #expect(saved.messages.last?.receipt?.remote == true)
        #expect(!model.accounts.claimReviewedTurn(proposal))
        let stored = try await SessionStore(directory: dir).load(id: saved.id)
        let encoded = String(decoding: try JSONEncoder().encode(stored), as: UTF8.self)
        #expect(!encoded.contains(image.base64) && !encoded.contains("data:image/jpeg") && !encoded.contains("image-fixture"))
        #expect(stored.messages.dropLast().last?.reviewedImageCount == 1)
        model.draftPrompt = "Later text only"
        let next = try model.previewCloud(.openAI, modelID: "gpt-6.3-astra", include: [prompt.id], budget: 1024)
        #expect(next.images.isEmpty && next.context.first?.content == "Image caption")
        try model.confirmCloud(next)
        try await finish(model)
        #expect(model.current?.messages.last?.content == "Text only fixture")
        #expect(model.usage.snapshot().day.requests == 3)
    }

    private func finish(_ model: ChatViewModel) async throws {
        for _ in 0..<500 where model.isGenerating { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!model.isGenerating)
    }

    @Test func routeRevocationAndStaleDraftDoNotAuthorizeImageTurn() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let options = URLSessionConfiguration.ephemeral
        options.protocolClasses = [ImageCloudFixture.self]
        let session = URLSession(configuration: options)
        defer { session.invalidateAndCancel() }
        let model = ChatViewModel(store: SessionStore(directory: dir), cloudSession: session, autoLoad: false)
        await model.accounts.connect(.openAI, key: "image-fixture")?.value
        let image = try CloudImageAttachment.normalize(CloudImageNormalizationTests.bitmap())
        model.draftPrompt = "Image caption"
        let proposal = try model.previewCloud(.openAI, modelID: "gpt-6.3-astra", include: [], budget: 1024, images: [image])
        model.draftPrompt = "Changed"
        #expect(throws: CloudIssue.expired) { try model.confirmCloud(proposal) }
        model.draftPrompt = "Image caption"
        let firstProject = model.projects.create("First allowed project")
        let secondProject = model.projects.create("Second allowed project")
        let first = try #require(firstProject)
        let second = try #require(secondProject)
        await model.newSession(in: first)
        model.draftPrompt = "Image caption"
        let scoped = try model.previewCloud(.openAI, modelID: "gpt-6.3-astra", include: [], budget: 1024, images: [image])
        let chatID = try #require(model.current?.id)
        model.projects.move(chatID, to: second)
        #expect(model.cloudAllowed)
        #expect(throws: CloudIssue.expired) { try model.confirmCloud(scoped) }
        model.accounts.disconnect(.openAI)
        #expect(throws: CloudIssue.expired) { try model.confirmCloud(proposal) }
        #expect(model.current?.messages.isEmpty == true && model.usage.snapshot().day.requests == 0)
    }
}
