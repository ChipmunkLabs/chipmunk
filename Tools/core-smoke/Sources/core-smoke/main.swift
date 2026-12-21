import Foundation
import ChipmunkCore

// CLT-only smoke checks mirroring Tests/ChipmunkCoreTests.
// Prints PASS/FAIL per check; exits non-zero if any check fails.

var failures = 0

func check(_ name: String, _ condition: Bool, detail: String = "") {
    if condition {
        print("PASS  \(name)")
    } else {
        failures += 1
        print("FAIL  \(name) \(detail)")
    }
}

func contentChunk(_ content: String) -> String {
    "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"\(content)\"},\"finish_reason\":null}]}\n\n"
}
func finishChunk(_ reason: String = "stop") -> String {
    "data: {\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"\(reason)\"}]}\n\n"
}
let doneSentinel = "data: [DONE]\n\n"

// MARK: - Stream parser

do {
    let r = OMLXStreamParser.parse(body: Data((contentChunk("Hello") + contentChunk(" world") + finishChunk() + doneSentinel).utf8))
    check("parser: valid completion", r.fullText == "Hello world" && r.completed && r.doneReason == "stop" && r.malformed == 0)
}
do {
    let r = OMLXStreamParser.parse(body: Data((contentChunk("Hello") + contentChunk(" world") + doneSentinel).utf8))
    check("parser: [DONE] without finish chunk is not complete", r.fullText == "Hello world" && !r.completed && r.malformed == 0)
}
do {
    let r = OMLXStreamParser.parse(body: Data((contentChunk("Hello") + "data: {\"choices\":[{\"delta\":{\"content\":\" wor").utf8))
    check("parser: truncated mid-line counts as malformed", r.fullText == "Hello" && !r.completed && r.malformed == 1)
}
do {
    let r = OMLXStreamParser.parse(body: Data((contentChunk("Hi") + "data: not json{\n" + finishChunk() + doneSentinel).utf8))
    check("parser: malformed line counted, good tokens kept", r.fullText == "Hi" && r.completed && r.malformed == 1)
}
do {
    var p = OMLXStreamParser()
    let t1 = p.feed(contentChunk("Hello").trimmingCharacters(in: .newlines))
    let t2 = p.feed(finishChunk().trimmingCharacters(in: .newlines))
    check("parser: incremental feed", t1 == "Hello" && t2 == nil && p.completed && p.result().fullText == "Hello")
}
do {
    let r = OMLXStreamParser.parse(body: Data([contentChunk("🐿️ hi"), finishChunk(), doneSentinel].joined().utf8))
    check("parser: UTF-8 token preserved", r.fullText == "🐿️ hi" && r.completed)
}

// MARK: - Session store

// Each store check gets a fresh directory (test isolation).
func freshStore() -> (SessionStore, URL) {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("chipmunk-smoke-\(UUID().uuidString)", isDirectory: true)
    return (SessionStore(directory: dir), dir)
}

do {
    let (store, dir) = freshStore()
    defer { try? FileManager.default.removeItem(at: dir) }
    let session = try await store.create(title: "Alpha", model: "Haiku 9.9")
    let summaries = try await store.listSessions()
    let loaded = try await store.load(id: session.id)
    check("store: create/list/load", summaries.count == 1 && summaries.first?.title == "Alpha"
          && loaded.model == "Haiku 9.9" && loaded.messages.isEmpty)
} catch {
    check("store: create/list/load", false, detail: "\(error)")
}

do {
    let (store, dir) = freshStore()
    defer { try? FileManager.default.removeItem(at: dir) }
    let session = try await store.create()
    var updated = try await store.appendUserMessage(to: session, content: "hi")
    updated = try await store.appendAssistantMessage(to: updated, content: "hello", state: .complete)
    let reloaded = try await store.load(id: session.id)
    check("store: monotonic positions", updated.messages.map(\.position) == [1, 2]
          && reloaded.messages.count == 2 && reloaded.messages[1].state == .complete)
} catch {
    check("store: monotonic positions", false, detail: "\(error)")
}

do {
    let (store, dir) = freshStore()
    defer { try? FileManager.default.removeItem(at: dir) }
    let session = try await store.create(title: "Survives restart")
    _ = try await store.appendUserMessage(to: session, content: "still here?")
    let reopened = SessionStore(directory: dir)
    let loaded = try await reopened.load(id: session.id)
    check("store: persistence across instances", loaded.messages.count == 1
          && loaded.messages.first?.content == "still here?")
} catch {
    check("store: persistence across instances", false, detail: "\(error)")
}

do {
    let (store, dir) = freshStore()
    defer { try? FileManager.default.removeItem(at: dir) }
    let session = try await store.create(title: "Before")
    _ = try await store.rename(session, title: "After")
    let renamedOK = (try await store.load(id: session.id).title) == "After"
    try await store.delete(id: session.id)
    var threw = false
    do { _ = try await store.load(id: session.id) } catch { threw = true }
    let empty = try await store.listSessions().isEmpty
    check("store: rename and delete", renamedOK && threw && empty)
} catch {
    check("store: rename and delete", false, detail: "\(error)")
}

do {
    let (store, dir) = freshStore()
    defer { try? FileManager.default.removeItem(at: dir) }
    var threw = 0
    for badID in ["../escape", ""] {
        do { _ = try await store.load(id: badID) } catch { threw += 1 }
    }
    check("store: invalid IDs rejected", threw == 2)
}

// MARK: - OMLXClient error states (dead port; no server needed)

let deadClient = OMLXClient(baseURL: URL(string: "http://127.0.0.1:1")!)

do {
    let state = await deadClient.health()
    check("client: health reports unavailable on dead port", state == .unavailable)
}
do {
    do {
        _ = try await deadClient.listModels()
        check("client: listModels throws on dead port", false)
    } catch {
        check("client: listModels throws on dead port", true)
    }
}
do {
    do {
        _ = try await deadClient.streamChat(model: "fake-model", messages: []) { _ in }
        check("client: streamChat throws on dead port", false)
    } catch {
        check("client: streamChat throws on dead port", true)
    }
}

print(failures == 0 ? "\nALL CHECKS PASSED" : "\n\(failures) CHECK(S) FAILED")
exit(failures == 0 ? 0 : 1)
