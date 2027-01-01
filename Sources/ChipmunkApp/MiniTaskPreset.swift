import Foundation
import SwiftUI
import ChipmunkCore

/// A reusable independent team plan, not a prompt, quote, execution or
/// model approval. Restore the exact reviewed local route, active member
/// profiles and resolved model IDs before using it again.
struct MiniTaskPreset: Codable, Identifiable, Equatable, Sendable {
    struct Recipient: Codable, Equatable, Sendable {
        let member: MiniChip
        let model: String
        var valid: Bool {
            member.active && member.validationError(in: [member]) == nil &&
                (1...1024).contains(model.utf8.count) && !model.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        }
        func matches(_ current: MiniChip, fallback: String) -> Bool {
            current.active && current.matchesReviewSnapshot(member) && current.model(fallback: fallback).utf8.elementsEqual(model.utf8)
        }
    }
    static let capacity = 20
    let id: UUID
    let title: String
    let created: Date
    let plan: MiniTaskPlan
    let routeDigest: String
    let recipients: [Recipient]

    init(title: String, plan: MiniTaskPlan, members: [MiniChip], endpoint: LocalAPIEndpoint,
         fallback: String, available: [String]) throws {
        id = UUID()
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        created = Date(); self.plan = plan
        routeDigest = MiniTaskPlan.routeDigest(endpoint.url.absoluteString)
        recipients = try plan.recipients(in: members).map { Recipient(member: $0, model: $0.model(fallback: fallback)) }
        guard valid, unavailableReason(members: members, endpoint: endpoint, fallback: fallback, available: available) == nil else {
            throw MiniChipIssue("Choose a unique name, exact active team and available local models before saving a plan.")
        }
    }
    var valid: Bool {
        (1...80).contains(title.utf8.count) && !title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) &&
            (Date.distantPast...Date.distantFuture).contains(created) && plan.isValid &&
            MiniTaskPlan.validRouteDigest(routeDigest) && plan.orderedIDs == recipients.map(\.member.id) &&
            recipients.allSatisfy(\.valid) && Set(recipients.map { $0.member.name.lowercased() }).count == recipients.count
    }
    static func validArchive(_ entries: [Self]) -> Bool {
        entries.count <= capacity && Set(entries.map(\.id)).count == entries.count &&
            Set(entries.map { $0.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")) }).count == entries.count &&
            entries.allSatisfy(\.valid)
    }
    func unavailableReason(members: [MiniChip], endpoint: LocalAPIEndpoint?, fallback: String,
                           available: [String]) -> String? {
        guard valid, let endpoint, routeDigest == MiniTaskPlan.routeDigest(endpoint.url.absoluteString),
              plan.parallelLimit == 1 || !endpoint.isOnDevice else {
            return "Restore the original local provider route to use this saved plan."
        }
        for entry in recipients {
            guard let current = members.first(where: { $0.id == entry.member.id }), entry.matches(current, fallback: fallback) else {
                return "Restore @\(entry.member.name)'s original active role and exact model, or create a new reviewed plan."
            }
            guard available.contains(where: { $0.utf8.elementsEqual(entry.model.utf8) }) else {
                return "The exact reviewed model for @\(entry.member.name) is unavailable."
            }
        }
        return nil
    }
}

struct MiniTaskPresetsView: View {
    @ObservedObject var team: MiniChips
    @ObservedObject var model: ChatViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var issue: String?
    @State private var remove: MiniTaskPreset?
    @State private var use: MiniTaskPreset?

    private var current: Bool { team.direct == nil && team.workingRoom == nil && !team.loadFailed && !model.isGenerating && model.canPickModel }
    private func reason(_ preset: MiniTaskPreset) -> String? {
        preset.unavailableReason(members: team.members, endpoint: model.endpoint, fallback: model.selectedModel, available: model.models.map(\.name))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "person.3.sequence", title: "Saved team plans",
                         detail: "Reusable exact independent roles · no prompts or approvals saved")
            Text("Save the current ordered contributors, their resolved models, optional synthesis and concurrency. Using a saved plan only prepares the next editable team review. You separately review the exact new brief and calls before sending.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if team.taskPresets.isEmpty {
                        Text("No saved plans yet. Configure a team review, then save its reusable setup below.").font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(team.taskPresets) { preset in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(verbatim: preset.title).font(.headline)
                                Spacer()
                                Text(preset.plan.executionLabel).font(.caption).foregroundStyle(.secondary)
                            }
                            ForEach(Array(preset.recipients.enumerated()), id: \.element.member.id) { index, recipient in
                                HStack(alignment: .top, spacing: 6) {
                                    Text(String(index + 1) + ".")
                                    Text("@" + recipient.member.name + " · " + recipient.member.role)
                                    Spacer()
                                    Text(verbatim: recipient.model).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                                }.font(.caption)
                            }
                            if let reason = reason(preset) {
                                Text(reason).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                            }
                            HStack {
                                Button("Remove…") { remove = preset }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!current)
                                Spacer()
                                Button("Use in next draft") {
                                    if team.taskPlan != nil && team.taskPlan != preset.plan { use = preset } else { stage(preset) }
                                }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!current || reason(preset) != nil)
                            }
                        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }.frame(maxHeight: .infinity)
            Divider()
            HStack {
                TextField("Name current team plan", text: $title).workspaceField()
                Button("Save current plan") {
                    do { try team.saveTaskPreset(title: title, using: model); title = ""; issue = nil }
                    catch { issue = error.localizedDescription }
                }.buttonStyle(ActionStyle(.quiet)).disabled(!current || team.taskPlan == nil || team.taskPresets.count >= MiniTaskPreset.capacity || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Text("\(team.taskPresets.count)/\(MiniTaskPreset.capacity) plans · no automatic removal").font(.caption).foregroundStyle(.secondary)
            if let issue { Text(issue).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack { Spacer(); Button("Done") { dismiss() }.buttonStyle(ActionStyle(.primary)) }
        }.padding(22).frame(width: 670, height: 570)
            .confirmationDialog("Replace current team plan?", isPresented: Binding(get: { use != nil }, set: { if !$0 { use = nil } }), titleVisibility: .visible) {
                Button("Replace plan") { if let use { stage(use) }; use = nil }
            } message: { Text("The current brief and selected quote stay unchanged. This only replaces the editable team plan; no request will be sent.") }
            .confirmationDialog("Remove saved team plan?", isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }), titleVisibility: .visible) {
                Button("Remove plan", role: .destructive) {
                    guard let remove else { return }
                    do { try team.removeTaskPreset(remove.id); self.remove = nil }
                    catch { issue = error.localizedDescription; self.remove = nil }
                }
            } message: { Text("Existing transcripts and brief stay unchanged. If loaded in the current draft, that setup becomes an ordinary editable team plan.") }
    }
    private func stage(_ preset: MiniTaskPreset) {
        do { try team.useTaskPreset(preset.id, using: model); dismiss() }
        catch { issue = error.localizedDescription }
    }
}
