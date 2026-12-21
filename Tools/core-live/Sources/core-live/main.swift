import Foundation
import ChipmunkCore

// Live checks for ChipmunkCore against a real oMLX server.
// Server-dependent checks SKIP (not fail) when oMLX is unreachable.

var failures = 0
var skips = 0

func pass(_ name: String) { print("PASS  \(name)") }
func fail(_ name: String, _ detail: String = "") {
    failures += 1
    print("FAIL  \(name) \(detail)")
}
func skip(_ name: String) {
    skips += 1
    print("SKIP  \(name) (omlx unavailable)")
}

let host = ProcessInfo.processInfo.environment["CHIPMUNK_OMLX_HOST"]
    ?? "http://127.0.0.1:8000"
let client = OMLXClient(baseURL: URL(string: host)!)

let health = await client.health()
guard case .connected(let defaultModel) = health else {
    print("oMLX not reachable at \(host); live checks skipped.")
    exit(0)
}
pass("health: connected (omlx \(defaultModel))")

let models: [ModelInfo]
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

// Try models in preference order (the server default, then Haiku, then
// the rest) until one actually streams: a configured model may be
// unloadable on this machine (corrupt files), which is a server-side
// error, not a client failure.
var candidates: [ModelInfo] = []
for preferred in [models.first { $0.name == defaultModel },
                  models.first { $0.name.hasPrefix("Haiku") }] {
    if let preferred, !candidates.contains(where: { $0.name == preferred.name }) {
        candidates.append(preferred)
    }
}
for m in models where !candidates.contains(where: { $0.name == m.name }) {
    candidates.append(m)
}
var streamedOK = false
for candidate in candidates {
    var streamed = ""
    do {
        let result = try await client.streamChat(
            model: candidate.name,
            messages: [ChatMessage(position: 1, role: .user, content: "Reply with exactly: omlx alive", state: .complete)]
        ) { token in
            streamed += token
        }
        if result.completed && result.malformed == 0 && !streamed.isEmpty {
            pass("stream: completed with \(streamed.count) chars from \(candidate.name)")
            streamedOK = true
            break
        }
        print("NOTE  stream from \(candidate.name): unexpected result (completed=\(result.completed) malformed=\(result.malformed))")
    } catch {
        print("NOTE  stream from \(candidate.name) threw: \(String(describing: error).prefix(160))")
    }
}
if !streamedOK {
    fail("stream: no model streamed successfully")
}

// Unknown model must surface as an HTTP error, not a silent empty reply.
do {
        _ = try await client.streamChat(
            model: "chipmunk-nonexistent-model",
            messages: [ChatMessage(position: 1, role: .user, content: "hi", state: .complete)]
        ) { _ in }
        fail("unknown model: expected an error")
    } catch let serverError as ModelServerError {
        if case .httpStatus = serverError {
            pass("unknown model: HTTP error surfaced")
        } else {
            fail("unknown model: unexpected error type", "\(serverError)")
        }
    } catch {
        fail("unknown model: unexpected error type", "\(error)")
    }

print(failures == 0 ? "\nALL LIVE CHECKS PASSED (\(skips) skipped)" : "\n\(failures) CHECK(S) FAILED")
exit(failures == 0 ? 0 : 1)
