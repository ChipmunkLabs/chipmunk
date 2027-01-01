import SwiftUI
import ChipmunkCore

struct MiniChipPortrait: View {
    let badge: MiniChip.Badge
    let size: CGFloat
    var facingRight: Bool? = nil

    private var color: Color {
        switch badge {
        case .investigator: return .indigo
        case .reviewer: return .teal
        case .builder: return .orange
        case .writer: return .pink
        case .teacher: return .blue
        case .planner: return .purple
        }
    }

    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.12))
            if let facingRight {
                ChipFace(facing: ChipFacing(
                    toward: CGPoint(x: facingRight ? 110 : -10, y: 52),
                    in: CGRect(x: 0, y: 0, width: 100, height: 100)
                )).frame(width: size * 0.9, height: size * 0.9)
            } else {
                ChipPortrait(size: size * 0.88)
            }
        }
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) {
            let diameter = max(14, size * 0.33)
            Image(systemName: badge.rawValue).font(.system(size: diameter * 0.5, weight: .bold))
                .foregroundStyle(.white).frame(width: diameter, height: diameter)
                .background(color.gradient, in: Circle())
                .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                .offset(x: diameter * 0.08, y: diameter * 0.03)
        }
        .accessibilityHidden(true)
    }
}

struct MiniChipEditor: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var team: MiniChips
    @State var member: MiniChip
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    private var isNew: Bool { !team.members.contains { $0.id == member.id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                MiniChipPortrait(badge: member.badge, size: 52)
                VStack(alignment: .leading, spacing: 6) {
                    Text(isNew ? "New MiniChip" : "Edit MiniChip").font(.title2.weight(.semibold))
                    HStack(spacing: 6) {
                        ForEach(MiniChip.Badge.allCases, id: \.self) { badge in
                            Button { member.badge = badge } label: {
                                Image(systemName: badge.rawValue).frame(width: 30, height: 26)
                                    .background(Color.accentColor.opacity(member.badge == badge ? 0.16 : 0),
                                                in: RoundedRectangle(cornerRadius: 7))
                            }
                            .buttonStyle(WorkspaceButtonStyle())
                            .accessibilityLabel(String(describing: badge).capitalized)
                            .accessibilityAddTraits(member.badge == badge ? .isSelected : [])
                        }
                    }
                }
            }
            if isNew {
                Menu("Start with a role preset") {
                    ForEach(MiniChip.rolePresets) { preset in
                        Button(preset.role) { member.applyPreset(preset) }
                    }
                }.help("Choose a starting role, then customize its name, instructions and model.")
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow {
                    Text("Name")
                    TextField("e.g. Maple", text: $member.name).workspaceField()
                }
                GridRow {
                    Text("Role")
                    TextField("e.g. Technical writer", text: $member.role).workspaceField()
                }
                GridRow {
                    Text("Local model")
                    WorkspaceChoice(label: "Local model", icon: "cpu", values: [""] + model.models.map(\.name),
                                    selection: $member.modelID, title: { value in
                        if value.isEmpty { return "Use chat model" }
                        return model.models.contains { $0.name == value } ? value : value + " (unavailable)"
                    })
                }
            }
            Toggle("Available for new assignments", isOn: Binding(get: { member.active }, set: { member.paused = $0 ? nil : true }))
            VStack(alignment: .leading, spacing: 6) {
                Text("Instructions").fontWeight(.medium)
                TextEditor(text: $member.instructions)
                    .font(.body).scrollContentBackground(.hidden)
                    .padding(8).frame(height: 106)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityLabel("Instructions")
                Text(failure ?? member.validationError(in: team.members) ??
                     "These instructions apply to team tasks and private messages.")
                    .font(.callout).foregroundStyle(failure == nil ? Color.readableSecondary : Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Button(isNew ? "Create MiniChip" : "Save") {
                    do {
                        let creating = isNew
                        try team.save(member)
                        if creating { team.select(member.id) }
                        dismiss()
                    } catch { failure = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction).buttonStyle(ActionStyle(.primary))
                .disabled(team.workingRoom != nil || member.validationError(in: team.members) != nil)
            }
        }
        .padding(24).frame(width: 472)
    }
}
