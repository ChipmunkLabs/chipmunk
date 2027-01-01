import Foundation

/// Errors surfaced from the local oMLX workflow. The UI shows these
/// honestly instead of guessing why a request failed.
public enum ModelServerError: Error, LocalizedError, Sendable {
    case httpStatus(Int, String)
    case incomplete(partialText: String, malformed: Int)
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code, let detail):
            return "model server returned \(code)\(detail.isEmpty ? "" : ": \(detail)")"
        case .incomplete:
            return "stream ended without completion record"
        case .transport(let message):
            return message
        }
    }
}

/// OpenAI-compatible local client with a legacy oMLX configuration.
/// oMLX exposes an OpenAI-compatible API: `/v1/models` for discovery,
/// `/v1/chat/completions` for chat (SSE streaming), `/health` for
/// liveness.
public actor OMLXClient {
    /// Bounds on a streamed response: one SSE line, and the whole
    /// response. Chat chunks are normally a few hundred bytes; these
    /// are safety limits, not expected operating ranges.
    static let maxLineBytes = 1 << 20 // 1 MiB
    static let maxResponseBytes = 32 << 20 // 32 MiB

    /// Opaque per-instance witness, never a key or account identifier.
    public nonisolated let reviewedClientID = UUID()

    private let baseURL: URL
    private let session: URLSession
    private let customEndpoint: LocalAPIEndpoint?
    private var usage: ModelUsageHooks?
    private var apiRoot: URL { customEndpoint?.url ?? baseURL.appendingPathComponent("v1") }

    private static let localSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    /// Custom servers do not inherit oMLX credentials or browser state.
    public init(endpoint: LocalAPIEndpoint, apiKey: String? = nil, session: URLSession? = nil, usage: ModelUsageHooks? = nil) {
        self.customEndpoint = endpoint
        self.baseURL = endpoint.url
        self.configuredAPIKey = apiKey
        self.session = session ?? Self.localSession
        self.usage = usage
    }

    private let configuredAPIKey: String?
    private var resolvedAPIKey: String?

    public init(
        baseURL: URL = URL(string: "http://127.0.0.1:8000")!,
        apiKey: String? = nil,
        session: URLSession = .shared,
        usage: ModelUsageHooks? = nil
    ) {
        self.customEndpoint = nil
        self.baseURL = baseURL
        self.configuredAPIKey = apiKey
        self.session = session
        self.usage = usage
    }

    /// An explicit reviewed route must bind the client that will send the
    /// request, not just a UI selection. The legacy auto-discovered oMLX
    /// client has no exact reviewed custom identity and cannot satisfy it.
    public nonisolated func matchesReviewedEndpoint(_ reviewed: LocalAPIEndpoint) -> Bool {
        guard let customEndpoint else { return false }
        return customEndpoint.url.absoluteString.utf8.elementsEqual(reviewed.url.absoluteString.utf8)
    }

    public func setUsageHooks(_ hooks: ModelUsageHooks) { usage = hooks }

    /// API key resolution: an explicitly supplied key, then the
    /// OMLX_API_KEY environment variable, then `auth.api_key` in the
    /// oMLX server's `~/.omlx/settings.json`. No key is ever written
    /// into the repository; without one, authenticated calls fail
    /// with the server's 401.
    private func apiKey() -> String? {
        if let resolved = resolvedAPIKey { return resolved }
        if let configured = configuredAPIKey, !configured.isEmpty {
            resolvedAPIKey = configured
        } else if let env = ProcessInfo.processInfo.environment["OMLX_API_KEY"], !env.isEmpty {
            resolvedAPIKey = env
        } else {
            resolvedAPIKey = Self.apiKeyFromOMLXSettings()
        }
        return resolvedAPIKey
    }

    private static func apiKeyFromOMLXSettings() -> String? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".omlx/settings.json")
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let auth = obj["auth"] as? [String: Any],
              let key = auth["api_key"] as? String, !key.isEmpty else { return nil }
        return key
    }

    private func setAuth(on request: inout URLRequest) {
        // For custom roots, never consult oMLX settings or environment variables.
        let credential = customEndpoint == nil ? apiKey() : configuredAPIKey
        if let key = credential, !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
    }

    /// Legacy oMLX health probe. Other providers use model discovery.
    public func health() async -> ConnectionState {
        if customEndpoint != nil {
            guard let models = try? await listModels() else { return .unavailable }
            return .connected(model: models.first?.name ?? "")
        }
        do {
            var request = URLRequest(url: baseURL.appendingPathComponent("health"))
            request.timeoutInterval = 2
            let (data, response) = try await session.data(for: request, delegate: LocalRedirectPolicy.shared)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let model = obj["default_model"] as? String else {
                return .unavailable
            }
            return .connected(model: model)
        } catch {
            return .unavailable
        }
    }

    public func listModels() async throws -> [ModelInfo] { try await listCatalog().models }

    public func listCatalog() async throws -> LocalModelCatalog {
        if customEndpoint?.isOnDevice == true { return try LocalModelCatalog(appleModels: AppleOnDevice.catalog()) }
        var request = URLRequest(url: apiRoot.appendingPathComponent("models"))
        request.timeoutInterval = 5
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        setAuth(on: &request)
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: LocalRedirectPolicy.shared)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url == request.url else {
                throw ModelServerError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? -1, "")
            }
            guard response.expectedContentLength <= LocalModelCatalog.maxBytes else { throw LocalModelCatalog.Invalid.oversized }
            var data = Data()
            for try await byte in bytes {
                guard data.count < LocalModelCatalog.maxBytes else { throw LocalModelCatalog.Invalid.oversized }
                data.append(byte)
            }
            try Task.checkCancellation()
            return try LocalModelCatalog(data: data)
        } catch let error as ModelServerError { throw error }
        catch let error as LocalModelCatalog.Invalid { throw ModelServerError.transport(error.localizedDescription) }
        catch { throw ModelServerError.transport(error.localizedDescription) }
    }

    /// Stream a chat completion. `onDelta` receives each token as it arrives.
    /// Throws `ModelServerError.incomplete` if the stream ends without a
    /// finish chunk, so callers save partial text as interrupted, never
    /// complete. Cancelling the calling task aborts the request
    /// (URLError.cancelled / CancellationError).
    public func streamChat(
        model: String,
        messages: [ChatMessage],
        systemPrompt: String? = nil,
        reasoningEffort: String? = nil,
        budgetOverride: LocalInferenceBudget? = nil,
        generation: LocalGenerationContract = .plainText,
        reportUsage: @escaping @Sendable (Int?, Int?) async -> Void = { _, _ in },
        onDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> OMLXStreamResult {
        try Task.checkCancellation()
        let maximumInputBytes = 2 * 1024 * 1024
        var inputBytes = systemPrompt?.utf8.count ?? 0
        guard messages.count <= 4096, inputBytes <= maximumInputBytes else {
            throw ModelServerError.transport("Local input exceeds Chipmunk's input bound; no inference was sent. Review a smaller context.")
        }
        for message in messages {
            let size = message.content.utf8.count
            guard size <= maximumInputBytes - inputBytes else {
                throw ModelServerError.transport("Local input exceeds Chipmunk's input bound; no inference was sent. Review a smaller context.")
            }
            inputBytes += size
        }
        if generation != .plainText {
            guard customEndpoint?.isOnDevice == true, model.utf8.elementsEqual(AppleOnDevice.modelID.utf8),
                  messages.count == 1, messages.first?.role == .user, reasoningEffort == nil else {
                throw ModelServerError.transport("This response format requires one Apple on-device request and no provider fallback.")
            }
        }
        if customEndpoint?.isOnDevice == true {
            let check = try await AppleOnDevice.contextCheck(model: model, messages: messages, system: systemPrompt, generation: generation)
            if check.exceeded { throw AppleOnDevice.Issue.tooLong }
        }
        try Task.checkCancellation()
        let witness = ReportedModelUsageWitness()
        let report: @Sendable (Int?, Int?) async -> Void = { input, output in
            if let value = witness.record(input: input, output: output) {
                await reportUsage(value.input, value.output)
            }
        }
        let observer = usage
        let configured = await observer?.localBudget() ?? .unrestricted
        let requestedBudget = budgetOverride.map { configured.tightened(by: $0) } ?? configured
        let budget = requestedBudget.tightened(by: generation.localBudget)
        let id = try await observer?.begin(model, customEndpoint?.isOnDevice == true)
        do {
            try Task.checkCancellation()
            let first = FirstVisibleTextProbe()
            let rawResult = try await streamWithBudget(budget, model: model, messages: messages, systemPrompt: systemPrompt,
                                                    reasoningEffort: reasoningEffort, generation: generation, reportUsage: report) { delta in
                guard !Task.isCancelled else { return }
                if let observer, let id, first.claim(delta) { await observer.firstVisibleDelta(id) }
                await onDelta(delta)
            }
            await report(rawResult.inputTokens, rawResult.outputTokens)
            let counts = witness.current
            let result = OMLXStreamResult(fullText: rawResult.fullText, completed: rawResult.completed,
                doneReason: rawResult.doneReason, malformed: rawResult.malformed,
                inputTokens: counts.input, outputTokens: counts.output, localStop: rawResult.localStop)
            if let id, let observer {
                let outcome: ModelUsageHooks.Outcome
                switch result.disposition {
                case .complete: outcome = .completed
                case .incomplete, .outputLimit: outcome = .interrupted
                default: outcome = .failed
                }
                await observer.finish(id, outcome, result.inputTokens, result.outputTokens)
            }
            return result
        } catch {
            if let id, let observer {
                let outcome: ModelUsageHooks.Outcome
                if error is CancellationError || Task.isCancelled { outcome = .cancelled }
                else if case ModelServerError.incomplete = error { outcome = .interrupted }
                else if (error as? AppleOnDevice.Issue) == .interrupted { outcome = .interrupted }
                else { outcome = .failed }
                let counts = witness.current
                await observer.finish(id, outcome, counts.input, counts.output)
            }
            throw error
        }
    }

    private func streamWithBudget(
        _ budget: LocalInferenceBudget, model: String, messages: [ChatMessage],
        systemPrompt: String?, reasoningEffort: String?, generation: LocalGenerationContract,
        reportUsage: @escaping @Sendable (Int?, Int?) async -> Void,
        onDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> OMLXStreamResult {
        guard budget.enabled else {
            return try await streamUntracked(model: model, messages: messages, systemPrompt: systemPrompt,
                                             reasoningEffort: reasoningEffort, generation: generation, reportUsage: reportUsage, onDelta: onDelta)
        }
        return try await LocalInferenceRace.run(
            visibleBytes: budget.output.bytes ?? Self.maxResponseBytes,
            timeout: budget.time.seconds.map { .seconds($0) }, receive: onDelta
        ) { receive in
            try await self.streamUntracked(model: model, messages: messages,
                systemPrompt: systemPrompt, reasoningEffort: reasoningEffort, generation: generation, reportUsage: reportUsage, onDelta: receive)
        }
    }

    private func streamUntracked(
        model: String, messages: [ChatMessage], systemPrompt: String?, reasoningEffort: String?, generation: LocalGenerationContract,
        reportUsage: @escaping @Sendable (Int?, Int?) async -> Void,
        onDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> OMLXStreamResult {
        if customEndpoint?.isOnDevice == true {
            return try await AppleOnDevice.stream(model: model, messages: messages, system: systemPrompt, generation: generation, reportUsage: reportUsage, onDelta: onDelta)
        }
        var request = URLRequest(url: apiRoot.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // A hung server must not hang the UI forever; the Stop button
        // still cancels promptly. Generous enough for slow local
        // generations, which keep the stream (and this bound) moving.
        request.timeoutInterval = 300
        setAuth(on: &request)
        var payload: [[String: String]] = messages.map {
            ["role": $0.role.rawValue, "content": $0.content]
        }
        if let systemPrompt {
            payload.insert(["role": "system", "content": systemPrompt], at: 0)
        }
        do {
            var body: [String: Any] = ["model": model, "messages": payload, "stream": true]
            if let reasoningEffort { body["reasoning_effort"] = reasoningEffort }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } catch {
            throw ModelServerError.transport(error.localizedDescription)
        }

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request, delegate: LocalRedirectPolicy.shared)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch {
            throw ModelServerError.transport(error.localizedDescription)
        }
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            // A custom server can echo prompts or secrets in an error body,
            // even if the app didn't attach an API key.
            if customEndpoint != nil {
                throw ModelServerError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? -1, "")
            }
            // Drain the error body for a useful message, if the server
            // returned one.
            var body = Data()
            do {
                for try await byte in bytes.prefix(8192) { body.append(byte) }
            } catch { /* fall through with whatever was collected */ }
            var detail = ""
            if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let error = obj["error"] as? [String: Any],
               let message = error["message"] as? String {
                detail = message
            }
            throw ModelServerError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? -1, detail)
        }

        // Decode at line boundaries only, so multi-byte UTF-8 characters
        // split across chunks are never corrupted. Bound the sizes so a
        // runaway or hostile stream cannot grow memory without limit;
        // exceeding a bound is a transport failure (saved as failed,
        // never complete).
        var parser = OMLXStreamParser()
        var framing = SSEWireFramer(maximumLineBytes: Self.maxLineBytes, maximumEventBytes: Self.maxLineBytes,
                                    maximumStreamBytes: Self.maxResponseBytes)
        do {
            for try await byte in bytes {
                if let output = try framing.feed(byte) {
                    switch output {
                    case .event(let event):
                        let token = parser.feed(event)
                        let counts = parser.reportedUsage
                        if counts.input != nil || counts.output != nil { await reportUsage(counts.input, counts.output) }
                        if let token { await onDelta(token) }
                    case .malformed: parser.noteMalformed()
                    }
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch let serverError as ModelServerError {
            throw serverError
        } catch is SSEWireFramer.Issue {
            throw ModelServerError.transport("stream exceeded size limit")
        } catch {
            throw ModelServerError.transport(error.localizedDescription)
        }
        if let output = framing.finish() {
            switch output {
            case .event(let event):
                        let token = parser.feed(event)
                        let counts = parser.reportedUsage
                        if counts.input != nil || counts.output != nil { await reportUsage(counts.input, counts.output) }
                        if let token { await onDelta(token) }
            case .malformed: parser.noteMalformed()
            }
        }

        let result = parser.result()
        guard result.completed else {
            throw ModelServerError.incomplete(partialText: result.fullText, malformed: result.malformed)
        }
        return result
    }
}
