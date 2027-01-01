import SwiftUI

struct MiniTaskPlanEditor: View {
    let members: [MiniChip]
    let existing: MiniTaskPlan?
    var allowsParallel = false
    let apply: (MiniTaskPlan?) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var contributors: [UUID] = []
    @State private var synthesizer: UUID?
    @State private var execution = MiniTaskPlan.Execution.serial
    @State private var problem: String?

    private var active: [MiniChip] { members.filter(\.active) }
    private var plan: MiniTaskPlan { .init(contributors: contributors, synthesizer: synthesizer, execution: execution == .serial ? nil : execution) }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label("Independent team review", systemImage: "person.2.wave.2").font(.title2.weight(.semibold))
            Text("Compare separate perspectives without one MiniChip influencing another. Optionally ask a different MiniChip to consolidate the findings.")
                .foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            Text("1. Choose at least two contributors in the desired order").fontWeight(.medium)
            ScrollView {
                VStack(spacing: 7) {
                    ForEach(active) { member in
                        Toggle(isOn: Binding(get: { contributors.contains(member.id) }, set: { on in
                            if on {
                                contributors.append(member.id)
                                if synthesizer == member.id { synthesizer = nil }
                            } else { contributors.removeAll { $0 == member.id } }
                        })) {
                            HStack {
                                MiniChipPortrait(badge: member.badge, size: 30)
                                VStack(alignment: .leading) {
                                    Text(member.name).fontWeight(.medium)
                                    Text(member.role).font(.caption).foregroundStyle(Color.readableSecondary)
                                }
                                Spacer()
                                if let index = contributors.firstIndex(of: member.id) {
                                    Text("#\(index + 1)").font(.caption.monospacedDigit())
                                }
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }.frame(height: min(240, CGFloat(max(1, active.count) * 48)))
            Picker("2. Final synthesis (optional)", selection: $synthesizer) {
                Text("No synthesis").tag(UUID?.none)
                ForEach(active.filter { !contributors.contains($0.id) }) { member in
                    Text("\(member.name) · \(member.role)").tag(Optional(member.id))
                }
            }
            WorkspaceChoice(label: "Execution", icon: "point.3.connected.trianglepath.dotted",
                            values: MiniTaskPlan.Execution.allCases.filter { $0.limit <= max(1, contributors.count) && (allowsParallel || $0 == .serial) },
                            selection: $execution, title: { $0.rawValue })
            Text(allowsParallel
                 ? "Parallel tasks make separate local requests and may use more memory. The server may queue them. Synthesis waits for all contributors; no automatic fallback or new permissions."
                 : "Apple Intelligence and unavailable servers use one-at-a-time reviews. Parallel work requires a configured local HTTP server.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            Text("Only the named recipients receive this brief; @mentions are text in this mode. The final reviewer receives the completed independent answers. No other chats, tools, or external writes are included. You still choose when to send.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if let problem { Text(problem).foregroundStyle(.red) }
            HStack {
                Button("Use normal handoff") { finish(nil) }.buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Button("Use \(plan.orderedIDs.count)-turn plan") { finish(plan) }
                    .keyboardShortcut(.defaultAction).buttonStyle(ActionStyle(.primary))
                    .disabled(!plan.isValid || (try? plan.recipients(in: members)) == nil)
            }
        }
        .padding(24).frame(width: 500)
        .onAppear {
            contributors = existing?.contributors.filter { id in active.contains { $0.id == id } } ?? Array(active.prefix(2).map(\.id))
            synthesizer = existing?.synthesizer
            execution = allowsParallel ? (existing?.execution ?? .serial) : .serial
            if let synthesizer, !active.contains(where: { $0.id == synthesizer }) { self.synthesizer = nil }
        }
        .onChange(of: contributors.count) { count in
            if execution.limit > count { execution = .serial }
        }
    }

    private func finish(_ plan: MiniTaskPlan?) {
        do { try apply(plan); dismiss() } catch { problem = error.localizedDescription }
    }
}
