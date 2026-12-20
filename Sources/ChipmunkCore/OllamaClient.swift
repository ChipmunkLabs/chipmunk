import Foundation

/// Errors surfaced from the local Ollama workflow. The UI shows these
/// honestly instead of guessing why a request failed.
public enum OllamaError: Error, LocalizedError, Sendable {
    case httpStatus(Int, String)
    case incomplete(partialText: String, malformed: Int)
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code, let detail):
            return "ollama returned \(code)\(detail.isEmpty ? "" : ": \(detail)")"
        case .incomplete:
            return "stream ended without completion record"
        case .transport(let message):
            return message
        }
    }
}

/// Client for the local Ollama server (loopback only, no cloud fallback).
/// Swift counterpart of src/ollama.js.
public actor OllamaClient {
    /// Bounds on a streamed response: one NDJSON line, and the whole
    /// response. Chat lines are normally a few KB; these are safety
    /// limits, not expected operating ranges.
    static let maxLineBytes = 1 << 20 // 1 MiB
    static let maxResponseBytes = 32 << 20 // 32 MiB

    private let baseURL: URL
    private let session: URLSession

    public init(
        baseURL: URL = URL(string: "http://127.0.0.1:11434")!,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL
        self.session = session
    }

    /// Health probe: reachable only if /api/version answers 200.
    public func health() async -> ConnectionState {
        do {
            var request = URLRequest(url: baseURL.appendingPathComponent("api/version"))
            request.timeoutInterval = 2
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let version = obj["version"] as? String else {
                return .unavailable
            }
            return .connected(version: version)
        } catch {
            return .unavailable
        }
    }

    public func listModels() async throws -> [OllamaModel] {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
        request.timeoutInterval = 5
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw OllamaError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw OllamaError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? -1, "")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = obj["models"] as? [[String: Any]] else {
            throw OllamaError.transport("unexpected /api/tags response")
        }
        return models.compactMap { m in
            guard let name = m["name"] as? String else { return nil }
            let details = m["details"] as? [String: Any]
            return OllamaModel(
                name: name,
                size: (m["size"] as? NSNumber)?.uint64Value,
                runner: details?["runner"] as? String,
                capabilities: (m["capabilities"] as? [String]) ?? []
            )
        }
    }

    /// Stream a chat completion. `onDelta` receives each token as it arrives.
    /// Throws `OllamaError.incomplete` if the stream ends without a
    /// `done: true` record, so callers save partial text as interrupted,
    /// never complete. Cancelling the calling task aborts the request
    /// (URLError.cancelled / CancellationError).
    public func streamChat(
        model: String,
        messages: [ChatMessage],
        onDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> OllamaStreamResult {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/chat"))
        request.httpMethod = "POST"
        // A hung server must not hang the UI forever; the Stop button
        // still cancels promptly. Generous enough for slow local
        // generations, which keep the stream (and this bound) moving.
        request.timeoutInterval = 300
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [[String: String]] = messages.map {
            ["role": $0.role.rawValue, "content": $0.content]
        }
        do {
            request.httpBody = try JSONSerialization.data(
                withJSONObject: ["model": model, "messages": payload, "stream": true]
            )
        } catch {
            throw OllamaError.transport(error.localizedDescription)
        }

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch {
            throw OllamaError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw OllamaError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? -1, "")
        }

        // Decode at line boundaries only, so multi-byte UTF-8 characters
        // split across chunks are never corrupted. Bound the sizes so a
        // runaway or hostile stream cannot grow memory without limit;
        // exceeding a bound is a transport failure (saved as failed,
        // never complete).
        var parser = OllamaStreamParser()
        var lineData = Data()
        var totalBytes = 0
        do {
            for try await byte in bytes {
                totalBytes += 1
                if totalBytes > Self.maxResponseBytes || lineData.count > Self.maxLineBytes {
                    throw OllamaError.transport("stream exceeded size limit")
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
        } catch let ollamaError as OllamaError {
            throw ollamaError
        } catch {
            throw OllamaError.transport(error.localizedDescription)
        }
        if !lineData.isEmpty {
            let line = String(decoding: lineData, as: UTF8.self)
            if let token = parser.feed(line) {
                await onDelta(token)
            }
        }

        let result = parser.result()
        guard result.completed else {
            throw OllamaError.incomplete(partialText: result.fullText, malformed: result.malformed)
        }
        return result
    }
}
