import Foundation
import ChipmunkCore
import SwiftUI
import AppKit

/// Three synthetic fixtures, not an intelligence leaderboard. Exact response
/// grammar avoids accepting prose, duplicate JSON keys or extra fields.
enum LocalReadinessCase: String, CaseIterable, Identifiable, Sendable {
    case arithmetic, emptyCase, ordering
    var id: Self { self }
    var title: String {
        switch self {
        case .arithmetic: return "Arithmetic / integer"
        case .emptyCase: return "Conditional / object"
        case .ordering: return "Ordering / array"
        }
    }
    var prompt: String {
        switch self {
        case .arithmetic: return #"Calculate 6 × 7. Return JSON only, one object with exactly the key "answer" and an integer value."#
        case .emptyCase: return #"Given an empty array, choose "empty", otherwise choose "nonempty". Return JSON only, one object with exactly the key "case" and your string value."#
        case .ordering: return #"Alphabetically sort ["beta","alpha"]. Return only the resulting JSON array of strings."#
        }
    }
    private var exactPattern: String {
        switch self {
        case .arithmetic: return #"\A[ \t\r\n]*\{[ \t\r\n]*"answer"[ \t\r\n]*:[ \t\r\n]*42[ \t\r\n]*\}[ \t\r\n]*\z"#
        case .emptyCase: return #"\A[ \t\r\n]*\{[ \t\r\n]*"case"[ \t\r\n]*:[ \t\r\n]*"empty"[ \t\r\n]*\}[ \t\r\n]*\z"#
        case .ordering: return #"\A[ \t\r\n]*\[[ \t\r\n]*"alpha"[ \t\r\n]*,[ \t\r\n]*"beta"[ \t\r\n]*\][ \t\r\n]*\z"#
        }
    }
    func succeeds(_ result: OMLXStreamResult) -> Bool {
        result.disposition == .complete && result.fullText.utf8.count <= 8192 &&
        result.fullText.range(of: exactPattern, options: .regularExpression) != nil
    }
}

struct LocalReadinessResult: Identifiable, Sendable {
    enum Outcome: String, Sendable { case correct = "Exact response", incorrect = "Different response", incomplete = "Incomplete / limited", failed = "Request failed", stopped = "Stopped" }
    let id = UUID()
    let slot: Int
    let fixture: LocalReadinessCase
    let outcome: Outcome
    let elapsed: Int
    let firstVisible: Int?
    let inputTokens: Int?
    let outputTokens: Int?
    let syntheticReply: String?
    static func report(_ results: [Self], expected: Int) -> String {
        let counts = results.filter { $0.outcome == .correct }.count
        var lines = ["Chipmunk local readiness · synthetic fixtures only", "Exact responses: \(counts)/\(results.count) attempted · \(expected) planned",
                     "Serial requests · maximum 30 seconds / 8 KiB of visible text each (owner limits may be tighter).",
                     "Observed timing is machine/route specific, not model quality or provider capacity."]
        for item in results {
            let first = item.firstVisible.map { "\($0) ms" } ?? "not observed"
            let input = item.inputTokens.map(String.init) ?? "unknown"
            let output = item.outputTokens.map(String.init) ?? "unknown"
            lines.append("Model \(item.slot + 1) · \(item.fixture.title) · \(item.outcome.rawValue) · elapsed \(item.elapsed) ms · first visible \(first) · tokens \(input) in / \(output) out")
        }
        lines.append("No model identifiers, endpoint, credentials, replies or user data included.")
        return lines.joined(separator: "\n")
    }
}

private actor ReadinessTiming {
    private let start = ContinuousClock.now
    private var first: Int?
    func mark(_ delta: String) {
        guard first == nil, !delta.isEmpty else { return }
        first = Self.ms(start.duration(to: .now))
    }
    func snapshot() -> (Int, Int?) { (Self.ms(start.duration(to: .now)), first) }
    private static func ms(_ duration: Duration) -> Int {
        let parts = duration.components
        return max(0, Int(parts.seconds) * 1000 + Int(parts.attoseconds / 1_000_000_000_000_000))
    }
}

enum LocalReadinessRunner {
    static let cap = LocalInferenceBudget(time: .thirtySeconds, output: .eightKiB)
    static func run(client: OMLXClient, model: String, slot: Int, fixture: LocalReadinessCase) async -> LocalReadinessResult {
        let timing = ReadinessTiming()
        do {
            let response = try await client.streamChat(model: model,
                messages: [.init(position: 0, role: .user, content: fixture.prompt, state: .complete)],
                budgetOverride: cap) { delta in await timing.mark(delta) }
            let (ms, first) = await timing.snapshot()
            let outcome: LocalReadinessResult.Outcome = fixture.succeeds(response) ? .correct :
                (response.disposition == .complete ? .incorrect : .incomplete)
            return .init(slot: slot, fixture: fixture, outcome: outcome, elapsed: ms, firstVisible: first,
                         inputTokens: response.inputTokens, outputTokens: response.outputTokens, syntheticReply: response.fullText)
        } catch {
            let (ms, first) = await timing.snapshot()
            return .init(slot: slot, fixture: fixture, outcome: Task.isCancelled ? .stopped : .failed,
                         elapsed: ms, firstVisible: first, inputTokens: nil, outputTokens: nil, syntheticReply: nil)
        }
    }
}

struct LocalModelReadinessSheet: View {
    @ObservedObject var model: ChatViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: [String] = []
    @State private var planned: [String] = []
    @State private var results: [LocalReadinessResult] = []
    @State private var running: UUID?
    @State private var copied = false
    @State private var notice: String?
    @State private var inspect: UUID?
    private var available: [String] { Array(Set(model.models.map(\.name))).sorted() }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "gauge.with.dots.needle.33percent", title: "Model readiness checks",
                detail: "Send three small synthetic JSON prompts per selected local model. No project or conversation content is included. Compare exact responses and observed timing on this route, not overall intelligence.")
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Choose up to 3 models").font(.headline)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(available, id: \.self) { name in
                                Toggle(isOn: Binding(get: { chosen.contains(name) }, set: { enabled in
                                    if enabled && chosen.count < 3 && !chosen.contains(name) { chosen.append(name) }
                                    if !enabled { chosen.removeAll { $0 == name } }
                                })) { Text(verbatim: name).lineLimit(2) }
                                .disabled(running != nil || (chosen.count >= 3 && !chosen.contains(name)))
                            }
                            if available.isEmpty { Text("No models discovered. Recheck the catalog.").foregroundStyle(Color.readableSecondary) }
                        }
                    }.frame(maxHeight: 170)
                    Text("Route: \(model.endpoint?.isOnDevice == true ? "Apple on-device" : "Configured loopback API")")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                }.frame(minWidth: 180, maxWidth: 250)
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Exact request preview").font(.headline)
                    ForEach(LocalReadinessCase.allCases) { fixture in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(fixture.title).font(.caption.weight(.semibold))
                            Text(fixture.prompt).font(.caption).textSelection(.enabled)
                        }
                    }
                    Text("Up to \(chosen.count * 3) requests · 30 s / 8 KiB per reply, or tighter existing owner limits. Existing usage guardrails still apply. No automatic model switch or retry.")
                        .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(12).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            if !results.isEmpty || running != nil {
                HStack {
                    Text("Results · \(results.count)/\(planned.count * 3)").font(.headline)
                    Spacer()
                    if running != nil { ProgressView().controlSize(.small) }
                    Button(copied ? "Copied report" : "Copy redacted report") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(LocalReadinessResult.report(results, expected: planned.count * 3), forType: .string)
                    }.disabled(results.isEmpty || running != nil)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(results) { result in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(verbatim: planned.indices.contains(result.slot) ? planned[result.slot] : "Model \(result.slot + 1)").font(.caption.weight(.semibold)).lineLimit(1)
                                    Text(result.fixture.title).font(.caption)
                                    Spacer()
                                    Text(result.outcome.rawValue).font(.caption.weight(.medium))
                                        .foregroundStyle(result.outcome == .correct ? Color.green : Color.warmAccent)
                                    Text("\(result.elapsed) ms").font(.caption.monospacedDigit())
                                    if result.syntheticReply != nil {
                                        Button(inspect == result.id ? "Hide reply" : "Inspect") { inspect = inspect == result.id ? nil : result.id }
                                    }
                                }
                                if inspect == result.id, let reply = result.syntheticReply {
                                    Text(verbatim: reply).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                }
                            }.padding(7).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }.frame(maxHeight: 235)
            }
            if let notice { Text(notice).font(.caption).foregroundStyle(Color.warmAccent) }
            HStack {
                Button("Done") { stop(); dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if running != nil { Button("Stop checks") { stop() }.buttonStyle(ActionStyle(.secondary)) }
                else { Button("Run \(chosen.count * 3) synthetic checks") { start() }.buttonStyle(ActionStyle(.primary))
                    .disabled(chosen.isEmpty || !model.canPickModel || !chosen.allSatisfy(available.contains)) }
            }
        }.padding(22).frame(width: 665).background(WorkspaceBackground())
            .onAppear { if chosen.isEmpty && available.contains(model.selectedModel) { chosen = [model.selectedModel] } }
            .onChange(of: model.endpoint) { _ in stop(); notice = "Route changed. Review the next check selection." }
            .onChange(of: model.resetEpoch) { _ in stop(); results = []; planned = []; chosen = []; notice = "Workspace changed." }
            .onDisappear { stop() }
    }
    private func start() {
        guard running == nil, let endpoint = model.endpoint, !chosen.isEmpty, chosen.count <= 3, chosen.allSatisfy(available.contains) else { return }
        let epoch = model.resetEpoch, names = chosen, id = UUID()
        planned = names; results = []; copied = false; inspect = nil; notice = nil; running = id
        let admitted = model.runWorkspaceTask(for: .settings) { client in
            defer { if running == id { running = nil } }
            for (slot, name) in names.enumerated() {
                for fixture in LocalReadinessCase.allCases {
                    guard running == id, !Task.isCancelled, model.endpoint == endpoint, model.resetEpoch == epoch,
                          model.models.contains(where: { $0.name == name }) else {
                        if running == id { notice = "Route or catalog changed. Remaining requests weren't sent." }
                        return
                    }
                    let result = await LocalReadinessRunner.run(client: client, model: name, slot: slot, fixture: fixture)
                    guard running == id else { return }
                    results.append(result)
                    if result.outcome == .failed || result.outcome == .stopped {
                        notice = "Stopped after an unsuccessful request. Review the route or usage guardrails before trying again."
                        return
                    }
                }
            }
        }
        if !admitted { running = nil; notice = "Wait for the current model task to finish and try again." }
    }
    private func stop() {
        guard running != nil else { return }
        // Do not claim a completed response from a cancelled in-flight check.
        running = nil; model.stopWorkspaceTask(for: .settings)
        notice = "Stopped. Completed receipt rows retained; unfinished checks weren't counted."
    }
}
