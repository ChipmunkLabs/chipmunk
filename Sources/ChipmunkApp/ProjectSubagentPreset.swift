import Foundation
import SwiftUI

/// Reusable owner-defined lineup settings, scoped to one project/provider.
/// No source paths, prompts, raw files, model replies, permissions or
/// automatic execution rules are saved.
struct ProjectSubagentPresetDraft: Codable, Equatable {
    let workerSetups: [ProjectSubagentWorkerSetup]
    let execution: MiniTaskPlan.Execution
    let format: ProjectSubagentReviewFormat
    var roles: [ProjectSubagentRole] { workerSetups.compactMap(\.role) }
    var synthesizes: Bool { workerSetups.last?.role == nil && !workerSetups.isEmpty }

    func valid(scope: ProjectSubagentScope) -> Bool {
        guard scope.valid, (2...6).contains(roles.count),
              roles == ProjectSubagentRole.allCases.filter(Set(roles).contains),
              Set(roles).count == roles.count,
              ProjectSubagentWorkerSetup.validLineup(workerSetups, roles: roles.map(Optional.some) + (synthesizes ? [nil] : [])),
              execution.limit <= roles.count, (execution == .serial || scope.provider == .local),
              format != .patchCandidates || !synthesizes else { return false }
        return true
    }
}

struct ProjectSubagentPreset: Identifiable, Codable, Equatable {
    let id: UUID
    let scope: ProjectSubagentScope
    let name: String
    let created: Date
    let settings: ProjectSubagentPresetDraft

    static func nameKey(_ value: String) -> String { value.lowercased() }

    static func validName(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            value.utf8.count <= 256 && value.count <= 64 &&
            !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    var valid: Bool {
        Self.validName(name) && (Date.distantPast...Date.distantFuture).contains(created) &&
            settings.valid(scope: scope)
    }
}

struct ProjectSubagentPresetView: View {
    @ObservedObject var history: ProjectSubagentHistory
    let scope: ProjectSubagentScope
    let currentSettings: ProjectSubagentPresetDraft?
    let stillCurrent: () -> Bool
    let use: (ProjectSubagentPreset) throws -> Void
    @State private var selectedID: UUID?
    @State private var name = ""
    @State private var issue: String?
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss

    private var presets: [ProjectSubagentPreset] { history.rolePresets(in: scope) }
    private var selected: ProjectSubagentPreset? { selectedID.flatMap { history.rolePreset($0, in: scope) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            SheetHeading(icon: "person.3.sequence", title: "Role presets", detail: "Reusable owner choices · current project and configured provider")
            Text("A preset saves only the role lineup, exact model IDs, optional focus, report format and execution mode. It does not save the task brief, sources or permissions and cannot start work. Review all sources and new calls after using one.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !stillCurrent() {
                Text("The active project or provider changed. Reopen presets in the intended scope.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let historyIssue = history.issue { Text(historyIssue).font(.caption).foregroundStyle(.orange) }
            if let issue { Text(issue).font(.caption).foregroundStyle(.orange) }
            HStack(alignment: .top, spacing: 12) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        if presets.isEmpty { Text("No presets saved here yet.").foregroundStyle(.secondary).font(.caption) }
                        ForEach(presets) { preset in
                            Button { selectedID = preset.id; issue = nil } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: preset.name).font(.callout.weight(.medium))
                                    Text("\(preset.settings.workerSetups.count) role(s) · " + preset.settings.execution.rawValue)
                                        .font(.caption2).foregroundStyle(.secondary)
                                }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(selectedID == preset.id ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04),
                                                in: RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(width: 190)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if let selected {
                            Text(verbatim: selected.name).font(.headline)
                            Text(selected.settings.format.rawValue + " · " + selected.settings.execution.rawValue)
                                .font(.caption).foregroundStyle(.secondary)
                            ForEach(selected.settings.workerSetups) { setup in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(setup.id).font(.callout.weight(.medium))
                                    Text(verbatim: setup.modelID).font(.caption).textSelection(.enabled)
                                    if !setup.focus.isEmpty {
                                        Text(verbatim: setup.focus).font(.caption).textSelection(.enabled)
                                    }
                                }
                            }
                            HStack {
                                Button("Delete preset…", role: .destructive) { deleting = true }
                                    .buttonStyle(ActionStyle(.danger, compact: true))
                                Spacer()
                                Button("Use settings") {
                                    do { try use(selected); dismiss() }
                                    catch { issue = error.localizedDescription }
                                }.buttonStyle(ActionStyle(.primary, compact: true)).disabled(!stillCurrent())
                            }
                        } else {
                            Text("Select a preset to review its exact model and focus choices.").font(.callout).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxWidth: .infinity)
            }.frame(maxHeight: .infinity)
            Divider()
            Text("Save the currently configured roles").font(.headline)
            if currentSettings != nil {
                HStack {
                    TextField("Preset name", text: $name).workspaceField()
                    Button("Save preset") {
                        do {
                            guard let currentSettings else { return }
                            let preset = try history.saveRolePreset(name: name, scope: scope, settings: currentSettings)
                            selectedID = preset.id; name = ""; issue = nil
                        } catch { issue = error.localizedDescription }
                    }.buttonStyle(ActionStyle(.primary))
                        .disabled(!stillCurrent() || history.issue != nil || !ProjectSubagentPreset.validName(name))
                }
            } else {
                Text("Configure at least two available roles and a valid execution mode before saving a preset.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text("\(history.rolePresets.count) / \(ProjectSubagentHistory.presetCapacity) saved presets across this Mac. No automatic eviction.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
            }
        }.padding(22).frame(width: 680, height: 580)
            .onAppear { if selectedID == nil { selectedID = presets.first?.id } }
            .confirmationDialog("Delete this role preset?", isPresented: $deleting, titleVisibility: .visible) {
                Button("Delete preset", role: .destructive) {
                    guard let selected else { return }
                    do { try history.deleteRolePreset(selected.id, in: scope); selectedID = nil }
                    catch { issue = error.localizedDescription }
                }
            } message: { Text("Saved reports and completed tasks are unaffected.") }
    }
}
