import Foundation
import CryptoKit
import SwiftUI
import ChipmunkCore

/// Ephemeral initial multi-call approval. Bind exactly the owner draft,
/// selected room, ordered role profiles/resolved models, quote, concurrency
/// plan and configured route. No history mutation or provider reservation.
struct MiniInitialApproval: Identifiable {
    var id: UUID { requestID }
    let requestID: UUID
    let room: UUID
    let routeLabel: String
    let routeDigest: String
    let clientID: UUID
    let manifestDigest: Data
    let expires: Date
    let prompt: String
    let reference: MiniAssignment.Reference?
    let evidenceEntries: [MiniEvidenceEntry]
    let plan: MiniTaskPlan
    let turns: [MiniAssignment.Turn]

    private struct Profile: Encodable {
        let memberID: UUID
        let name: String
        let badge: MiniChip.Badge
        let model: String
        let profile: MiniChip?
        init(_ turn: MiniAssignment.Turn) {
            memberID = turn.memberID; name = turn.name; badge = turn.badge; model = turn.model; profile = turn.profile
        }
    }
    private struct Manifest: Encodable {
        let requestID: UUID
        let room: UUID
        let routeDigest: String
        let clientID: UUID
        let prompt: String
        let reference: MiniAssignment.Reference?
        let evidenceEntries: [MiniEvidenceEntry]
        let plan: MiniTaskPlan
        let turns: [Profile]
    }

    init(room: UUID, prepared: MiniAssignment, endpoint: LocalAPIEndpoint, clientID: UUID, now: Date = Date()) throws {
        guard let plan = prepared.plan, plan.isValid, room == MiniChipArchive.teamID,
              plan.orderedIDs == prepared.turns.map(\.memberID),
              prepared.turns.allSatisfy({ $0.state == .queued && $0.profile != nil && $0.dispatch == nil }),
              prepared.executionRouteDigest == MiniTaskPlan.routeDigest(endpoint.url.absoluteString),
              (1...96 * 1024).contains(prepared.prompt.utf8.count), MiniEvidenceEntry.validate(prepared.evidenceEntries) else {
            throw MiniChipIssue("The exact independent team plan is unavailable. Review the current recipients and route.")
        }
        requestID = prepared.id; self.room = room; self.plan = plan
        routeLabel = endpoint.label; routeDigest = MiniTaskPlan.routeDigest(endpoint.url.absoluteString); self.clientID = clientID
        prompt = prepared.prompt; reference = prepared.reference; evidenceEntries = prepared.evidenceEntries; turns = prepared.turns
        expires = now.addingTimeInterval(300)
        let manifest = Manifest(requestID: requestID, room: room, routeDigest: routeDigest, clientID: clientID, prompt: prompt,
                                reference: reference, evidenceEntries: evidenceEntries, plan: plan, turns: turns.map(Profile.init))
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        manifestDigest = Data(SHA256.hash(data: try encoder.encode(manifest)))
    }

    func matches(_ fresh: Self, now: Date = Date()) -> Bool {
        now < expires && requestID == fresh.requestID && room == fresh.room && routeDigest == fresh.routeDigest && clientID == fresh.clientID &&
            manifestDigest == fresh.manifestDigest
    }
}

struct MiniInitialReviewView: View {
    let approval: MiniInitialApproval
    let approve: (MiniInitialApproval) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "person.2.wave.2", title: "Review independent team calls",
                         detail: "\(approval.turns.count) new calls · \(approval.plan.executionLabel)")
            Text(verbatim: approval.routeLabel).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            Text("Only the exact approved contributors receive this brief and the shown, explicitly selected evidence. Independent turns do not see other answers. A distinct final synthesizer, if selected, receives the completed current contributions; no tools, other chats or external writes are included.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Task brief").font(.headline)
                    Text(verbatim: approval.prompt).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    if let reference = approval.reference {
                        DisclosureGroup("Owner-selected quote from @\(reference.author)") {
                            Text(verbatim: reference.excerpt).textSelection(.enabled)
                        }.font(.callout)
                    }
                    if !approval.evidenceEntries.isEmpty {
                        Text("Exact selected evidence excerpts").font(.headline)
                        MiniEvidencePreviewList(entries: approval.evidenceEntries)
                        Text("Only these shown excerpts are forwarded, never entire Artifact revisions or other room histories. Current durable sources are rechecked before each unsent initial call; changed sources stop remaining calls.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Divider()
                    Text("Exact new recipients and resolved models").font(.headline)
                    ForEach(approval.turns) { turn in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                MiniChipPortrait(badge: turn.badge, size: 30)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("@\(turn.name) · " + approval.plan.phase(for: turn.memberID)).font(.callout.weight(.medium))
                                    Text(verbatim: turn.model).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                    if let profile = turn.profile { Text(verbatim: profile.role).font(.caption).foregroundStyle(.secondary) }
                                }
                                Spacer()
                            }
                            if let profile = turn.profile, !profile.instructions.isEmpty {
                                DisclosureGroup("Exact role instructions") { Text(verbatim: profile.instructions).font(.caption).textSelection(.enabled) }
                            }
                        }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: .infinity)
            if let issue { Text(issue).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                Text("Exact approval expires after 5 minutes.").font(.caption).foregroundStyle(.secondary)
                Button("Approve \(approval.turns.count) new calls") {
                    do { try approve(approval); dismiss() } catch { issue = error.localizedDescription }
                }.buttonStyle(ActionStyle(.primary))
            }
        }.padding(22).frame(width: 700, height: 640)
    }
}
