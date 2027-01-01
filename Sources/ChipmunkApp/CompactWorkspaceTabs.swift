import SwiftUI

/// Intrinsic, quiet segmented selector for short groups of choices. It never
/// stretches to fill a wide settings pane. When the labels cannot fit, the
/// same choices become an ordinary accessible dropdown rather than clipping.
struct CompactWorkspaceTabs<Value: Hashable>: View {
    let label: String
    let options: [Value]
    @Binding var selection: Value
    let title: (Value) -> String
    var symbol: ((Value) -> String)? = nil
    var enabled: (Value) -> Bool = { _ in true }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ViewThatFits(in: .horizontal) {
            tabs.fixedSize(horizontal: true, vertical: false)
            dropdown
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    private var tabs: some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.self) { option in
                let selected = selection == option
                Button { selection = option } label: {
                    HStack(spacing: 5) {
                        if let symbol { Image(systemName: symbol(option)).imageScale(.small) }
                        Text(title(option)).lineLimit(1)
                    }
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Color.primary : Color.readableSecondary)
                    .padding(.horizontal, 11).frame(minHeight: 30)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(scheme == .dark ? Color(white: 0.26) : Color.white)
                                .shadow(color: .black.opacity(scheme == .dark ? 0.16 : 0.08), radius: 2, y: 1)
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(WorkspaceButtonStyle(radius: 8))
                .disabled(!enabled(option))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Color.primary.opacity(0.075)).allowsHitTesting(false))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: selection)
    }

    private var dropdown: some View {
        Menu {
            ForEach(options, id: \.self) { option in
                Button { selection = option } label: {
                    HStack {
                        Text(title(option))
                        if selection == option { Image(systemName: "checkmark") }
                    }
                }.disabled(!enabled(option))
            }
        } label: {
            HStack(spacing: 7) {
                if let symbol { Image(systemName: symbol(selection)).imageScale(.small) }
                Text(title(selection)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 3)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.readableSecondary)
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.primary)
            .padding(.horizontal, 11).frame(minHeight: 34)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.09)).allowsHitTesting(false))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(label).accessibilityValue(title(selection))
    }
}
