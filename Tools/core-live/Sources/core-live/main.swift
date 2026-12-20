import Foundation
import ChipmunkCore

// Live checks for ChipmunkCore against a real Ollama server.
// Server-dependent checks SKIP (not fail) when Ollama is unreachable.

var failures = 0
var skips = 0

func pass(_ name: String) { print("PASS  \(name)") }
func fail(_ name: String, _ detail: String = "") {
    failures += 1
    print("FAIL  \(name) \(detail)")
}
func skip(_ name: String) {
    skips += 1
    print("SKIP  \(name) (ollama unavailable)")
}

let host = ProcessInfo.processInfo.environment["CHIPMUNK_OLLAMA_HOST"]
    ?? "http://127.0.0.1:11434"
let client = OllamaClient(baseURL: URL(string: host)!)

let health = await client.health()
guard case .connected(let version) = health else {
    print("Ollama not reachable at \(host); live checks skipped.")
    exit(0)
}
pass("health: connected (ollama \(version))")

let models: [OllamaModel]
do {
    models = try await client.listModels()
    if models.isEmpty {
        fail("discovery: expected at least one model")
    } else {
        pass("discovery: \(models.count) model(s) found")
    }
} catch {
    fail("discovery: listModels threw", "\(error)")
    print("\(failures) CHECK(S) FAILED")
    exit(1)
}

// Prefer a small model for speed if present, else the first available.
let model = models.first { $0.name.hasPrefix("Haiku") }?.name
    ?? models.first { $0.name.hasPrefix("gemma") }?.name
    ?? models.first?.name

if let model {
    var streamed = ""
    do {
        let result = try await client.streamChat(
            model: model,
            messages: [ChatMessage(position: 1, role: .user, content: "Reply with exactly: swift alive", state: .complete)]
        ) { token in
            streamed += token
        }
        if result.completed && result.malformed == 0 && !streamed.isEmpty {
            pass("stream: completed with \(streamed.count) chars from \(model)")
        } else {
            fail("stream: unexpected result", "completed=\(result.completed) malformed=\(result.malformed) text=\(streamed)")
        }
    } catch {
        fail("stream: threw", "\(error)")
    }

    // Unknown model must surface as an HTTP error, not a silent empty reply.
    do {
        _ = try await client.streamChat(
            model: "chipmunk-nonexistent-model:latest",
            messages: [ChatMessage(position: 1, role: .user, content: "hi", state: .complete)]
        ) { _ in }
        fail("unknown model: expected an error")
    } catch let ollamaError as OllamaError {
        if case .httpStatus = ollamaError {
            pass("unknown model: HTTP error surfaced")
        } else {
            fail("unknown model: unexpected error type", "\(ollamaError)")
        }
    } catch {
        fail("unknown model: unexpected error type", "\(error)")
    }
}

print(failures == 0 ? "\nALL LIVE CHECKS PASSED (\(skips) skipped)" : "\n\(failures) CHECK(S) FAILED")
exit(failures == 0 ? 0 : 1)
