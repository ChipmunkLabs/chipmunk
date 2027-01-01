import Foundation
import CryptoKit
import SwiftUI
import ChipmunkCore

/// A durable claim written before a provider call. The claim means the
/// request may have been dispatched; it is not a completed success receipt.
struct MiniTurnDispatch: Codable, Equatable, Sendable {
    let attempt: Int
    let startedAt: Date
    let routeDigest: String
    var valid: Bool {
        (1...10_001).contains(attempt) &&
            (Date.distantPast...Date.distantFuture).contains(startedAt) &&
            MiniTaskPlan.validRouteDigest(routeDigest)
    }
}

extension MiniTaskPlan {
    static func validRouteDigest(_ digest: String) -> Bool {
        digest.utf8.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// The incomplete outputs from one prior attempt are kept exactly. They are
/// historical evidence only, never context for an automatic retry, handoff
/// or synthesis. Previous completed contributions are already retained in
/// the current task and need not be duplicated here.
struct MiniAttemptReceipt: Identifiable, Codable, Equatable, Sendable {
    struct Turn: Identifiable, Codable, Equatable, Sendable {
        let id: UUID
        let memberID: UUID
        let name: String
        let model: String
        let state: MiniAssignment.Turn.State
        let text: String
        let problem: String?
        let dispatch: MiniTurnDispatch?

        init(_ turn: MiniAssignment.Turn) {
            id = turn.id; memberID = turn.memberID; name = turn.name; model = turn.model
            state = turn.state; text = turn.text; problem = turn.problem; dispatch = turn.dispatch
        }

        var valid: Bool {
            (state == .failed || state == .stopped) && !name.isEmpty && name.count <= 24 &&
                (1...4096).contains(model.utf8.count) && text.utf8.count <= 96 * 1024 &&
                (problem?.utf8.count ?? 0) <= 8192 && (dispatch?.valid ?? true)
        }
    }

    static let capacity = 5
    var id: Int { attempt }
    let attempt: Int
    let recordedAt: Date
    let routeDigest: String?
    let turns: [Turn]

    init(task: MiniAssignment, recordedAt: Date = Date()) throws {
        attempt = task.attempt ?? 1
        self.recordedAt = recordedAt
        routeDigest = task.executionRouteDigest
        turns = task.turns.filter { $0.state != .complete }.map(Turn.init)
        guard valid else { throw MiniChipIssue("The unfinished task has an inconsistent prior receipt. Start a new task instead.") }
    }

    var valid: Bool {
        (1...10_000).contains(attempt) &&
            (Date.distantPast...Date.distantFuture).contains(recordedAt) &&
            (routeDigest.map(MiniTaskPlan.validRouteDigest) ?? true) &&
            (1...MiniChipArchive.maxMembers).contains(turns.count) &&
            Set(turns.map(\.id)).count == turns.count &&
            Set(turns.map(\.memberID)).count == turns.count &&
            turns.allSatisfy {
                $0.valid &&
                    ($0.dispatch.map { claim in claim.attempt == attempt && (routeDigest == nil || routeDigest == claim.routeDigest) } ?? true)
            }
    }
}

/// Pure, ephemeral owner preview. The digest binds the complete original task
/// including prior outputs, the selected room, exact route and current
/// resolved unfinished profiles/models. It is checked again before reserving
/// a slot, and a fresh prepared task is produced from the current state.
struct MiniRetryApproval: Identifiable {
    let id = UUID()
    let room: UUID
    let taskID: UUID
    let attempt: Int
    let routeLabel: String
    let routeDigest: String
    let clientID: UUID
    let originalDigest: Data
    let dispatchDigest: Data
    let prompt: String
    let reference: MiniAssignment.Reference?
    let evidenceEntries: [MiniEvidenceEntry]
    let structured: Bool
    let retained: [MiniAssignment.Turn]
    let pending: [MiniAssignment.Turn]
    let previousReceipt: MiniAttemptReceipt

    private struct DispatchProfile: Encodable {
        let memberID: UUID
        let name: String
        let badge: MiniChip.Badge
        let model: String
        let profile: MiniChip?
        init(_ turn: MiniAssignment.Turn) {
            memberID = turn.memberID; name = turn.name; badge = turn.badge; model = turn.model; profile = turn.profile
        }
    }

    init(room: UUID, original: MiniAssignment, prepared: MiniAssignment,
         endpoint: LocalAPIEndpoint, clientID: UUID, previousReceipt: MiniAttemptReceipt) throws {
        self.room = room
        taskID = original.id
        attempt = prepared.attempt ?? 1
        routeLabel = endpoint.label
        routeDigest = MiniTaskPlan.routeDigest(endpoint.url.absoluteString); self.clientID = clientID
        prompt = original.prompt
        reference = original.reference
        evidenceEntries = original.evidenceEntries
        structured = original.plan != nil
        retained = prepared.turns.filter { $0.state == .complete }
        pending = prepared.turns.filter { $0.state == .queued }
        self.previousReceipt = previousReceipt
        originalDigest = try Self.digest(original)
        dispatchDigest = try Self.digest(pending.map(DispatchProfile.init))
    }

    private static func digest<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return Data(SHA256.hash(data: try encoder.encode(value)))
    }

    func matches(_ fresh: Self) -> Bool {
        room == fresh.room && taskID == fresh.taskID && attempt == fresh.attempt &&
            routeDigest == fresh.routeDigest && clientID == fresh.clientID && originalDigest == fresh.originalDigest &&
            dispatchDigest == fresh.dispatchDigest
    }
}

struct MiniRetryReviewView: View {
    let approval: MiniRetryApproval
    let approve: (MiniRetryApproval) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            SheetHeading(icon: "arrow.clockwise.circle", title: "Review unfinished work",
                         detail: "Attempt \(approval.attempt) · \(approval.pending.count) new model call(s)")
            Text(verbatim: approval.routeLabel)
                .font(.caption).textSelection(.enabled).foregroundStyle(.secondary)
            Text(approval.structured
                 ? "This independent review requires the original route, roles, instructions and resolved models. Completed replies are retained and never requested again."
                 : "This sequential handoff retains completed replies. Unfinished recipients use the currently reviewed roles and models shown below.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Interrupted requests may already have run. Approving creates new requests and preserves the previous attempt's unsuccessful output locally; that partial output is not included in new model context.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    Text("Original task brief").font(.headline)
                    Text(verbatim: approval.prompt).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let reference = approval.reference {
                        DisclosureGroup("Original owner-selected quote from @\(reference.author)") {
                            Text(verbatim: reference.excerpt).textSelection(.enabled)
                        }.font(.callout)
                    }
                    if !approval.evidenceEntries.isEmpty {
                        Text("Original approved evidence (saved excerpts only)").font(.headline)
                        MiniEvidencePreviewList(entries: approval.evidenceEntries)
                    }
                    if !approval.retained.isEmpty {
                        Divider()
                        Text("Retained completed replies").font(.headline)
                        ForEach(approval.retained) { turn in
                            DisclosureGroup {
                                Text(verbatim: turn.text).textSelection(.enabled)
                            } label: {
                                Label("@\(turn.name) · \(turn.model) · no new request", systemImage: "checkmark.circle")
                                    .font(.callout)
                            }
                        }
                    }
                    Divider()
                    Text("New calls to approve").font(.headline)
                    ForEach(approval.pending) { turn in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("@\(turn.name) · \(turn.model)").font(.callout.weight(.medium))
                            if let profile = turn.profile {
                                Text(verbatim: profile.role).font(.caption).foregroundStyle(.secondary)
                                DisclosureGroup("Exact role instructions") {
                                    Text(verbatim: profile.instructions).textSelection(.enabled)
                                }.font(.caption)
                            }
                        }
                    }
                    Divider()
                    Text("Previous unsuccessful output · not reused").font(.headline)
                    ForEach(approval.previousReceipt.turns) { turn in
                        DisclosureGroup {
                            if let problem = turn.problem { Text(verbatim: problem).font(.caption).foregroundStyle(.secondary) }
                            if turn.text.isEmpty { Text("No text recorded.").foregroundStyle(.secondary) }
                            else { Text(verbatim: MiniAttemptPresentation.preview(turn.text)).textSelection(.enabled) }
                        } label: {
                            Text("@\(turn.name) · \(turn.state.rawValue) · " +
                                 (turn.dispatch == nil ? "No dispatch claim" : "Request may have run"))
                                .font(.callout)
                        }
                    }
                }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: .infinity)
            if let issue { Text(issue).font(.callout).foregroundStyle(.orange) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Approve \(approval.pending.count) new call(s)") {
                    do { try approve(approval); dismiss() }
                    catch { issue = error.localizedDescription }
                }.buttonStyle(ActionStyle(.primary))
            }
        }.padding(22).frame(width: 680, height: 610)
    }
}

enum MiniAttemptPresentation {
    static func preview(_ text: String, limit: Int = 8 * 1024) -> String {
        let bytes = text.utf8
        guard bytes.count > limit else { return text }
        return String(decoding: bytes.prefix(limit), as: UTF8.self) + "\n[Excerpt shortened; full prior output remains in local history.]"
    }
}
