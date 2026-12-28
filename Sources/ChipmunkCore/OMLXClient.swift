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

    private let baseURL: URL
    private let session: URLSession
    private let customEndpoint: LocalAPIEndpoint?
    private var apiRoot: URL { customEndpoint?.url ?? baseURL.appendingPathComponent("v1") }

    private static let localSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    /// Custom servers do not inherit oMLX credentials or browser state.
    public init(endpoint: LocalAPIEndpoint, apiKey: String? = nil, session: URLSession? = nil) {
        self.customEndpoint = endpoint
        self.baseURL = endpoint.url
        self.configuredAPIKey = apiKey
        self.session = session ?? Self.localSession
    }

    private let configuredAPIKey: String?
    private var resolvedAPIKey: String?

    public init(
        baseURL: URL = URL(string: "http://127.0.0.1:8000")!,
        apiKey: String? = nil,
        session: URLSession = .shared
    ) {
        self.customEndpoint = nil
        self.baseURL = baseURL
        self.configuredAPIKey = apiKey
        self.session = session
    }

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

    public func listModels() async throws -> [ModelInfo] {
        var request = URLRequest(url: apiRoot.appendingPathComponent("models"))
        request.timeoutInterval = 5
        setAuth(on: &request)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: LocalRedirectPolicy.shared)
        } catch {
            throw ModelServerError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw ModelServerError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? -1, "")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = (obj["data"] ?? obj["models"]) as? [[String: Any]] else {
            throw ModelServerError.transport("unexpected /v1/models response")
        }
        return models.compactMap(ModelInfo.init(catalogEntry:))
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
        onDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> OMLXStreamResult {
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
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            // A server can echo a rejected token in the response body.
            if customEndpoint != nil, configuredAPIKey != nil {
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
        var lineData = Data()
        var totalBytes = 0
        do {
            for try await byte in bytes {
                totalBytes += 1
                if totalBytes > Self.maxResponseBytes || lineData.count > Self.maxLineBytes {
                    throw ModelServerError.transport("stream exceeded size limit")
                }
                if byte == UInt8(ascii: "\n") {
                    let line = String(decoding: lineData, as: UTF8.self)
                    lineData.removeAll(keepingCapacity: true)
                    if let token = parser.feed(line) {
                        await onDelta(token)
                    }
                } else {
                    lineData.append(byte)
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch let serverError as ModelServerError {
            throw serverError
        } catch {
            throw ModelServerError.transport(error.localizedDescription)
        }
        if !lineData.isEmpty {
            let line = String(decoding: lineData, as: UTF8.self)
            if let token = parser.feed(line) {
                await onDelta(token)
            }
        }

        let result = parser.result()
        guard result.completed else {
            throw ModelServerError.incomplete(partialText: result.fullText, malformed: result.malformed)
        }
        return result
    }
}
