import SwiftUI

/// Lightweight controls shared by workspace sheets, launchers and toolbars.
struct ActionStyle: ButtonStyle {
    enum Role { case primary, secondary, quiet, danger }
    var role: Role = .secondary
    var compact = false

    init(_ role: Role = .secondary, compact: Bool = false) {
        self.role = role
        self.compact = compact
    }

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, role: role, compact: compact)
    }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let role: Role
        let compact: Bool
        @Environment(\.isEnabled) var enabled
        @Environment(\.colorScheme) var scheme
        @Environment(\.workspaceTheme) var theme
        @Environment(\.accessibilityReduceMotion) var reduceMotion
        @State private var hover = false
        private var strong: Bool { role == .primary || role == .danger }
        private var surface: Color {
            if role == .primary {
                if let accent = theme.customAccent { return accent.readable(dark: scheme == .dark).color }
                return scheme == .dark ? .white : Color(white: 0.12)
            }
            if role == .danger { return Color(red: 0.76, green: 0.16, blue: 0.16) }
            return .primary.opacity(hover && enabled ? 0.11 : role == .quiet ? 0 : 0.065)
        }
        private var ink: Color {
            if role == .primary, theme.customAccent != nil { return theme.customControlInk(dark: scheme == .dark) }
            return strong ? (scheme == .dark && role == .primary ? Color.black : Color.white) : .primary
        }

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: compact ? 8 : 11, style: .continuous)
            configuration.label.font(.system(size: compact ? 12 : 13, weight: .medium))
                .foregroundStyle(ink)
                .lineLimit(1).padding(.horizontal, compact ? 10 : 15)
                .frame(minHeight: compact ? 27 : 35)
                .background(surface, in: shape)
                .contentShape(shape)
                .opacity(!enabled ? 0.38 : configuration.isPressed ? 0.64 : (hover && strong ? 0.86 : 1))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hover)
                .onHover { hover = $0 }
        }
    }
}

struct WorkspaceTabs<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let title: (Value) -> String
    var symbol: ((Value) -> String)? = nil
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let current = selection == option
                Button { selection = option } label: {
                    HStack(spacing: 6) {
                        if let symbol { Image(systemName: symbol(option)) }
                        Text(title(option)).lineLimit(1)
                    }
                    .font(.system(size: 12, weight: current ? .semibold : .medium))
                    .foregroundStyle(current ? Color.primary : Color.readableSecondary)
                    .frame(maxWidth: .infinity, minHeight: 29)
                    .background {
                        if current {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(scheme == .dark ? Color(white: 0.29) : Color.white)
                                .shadow(color: .black.opacity(0.1), radius: 2, y: 1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButtonStyle(radius: 8))
                .accessibilityAddTraits(current ? .isSelected : [])
            }
        }
        .padding(3).background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selection)
    }
}

extension View {
    func workspaceField(focused: Bool = false, radius: CGFloat = 11) -> some View {
        modifier(WorkspaceFieldChrome(focused: focused, radius: radius))
    }
}

private struct WorkspaceFieldChrome: ViewModifier {
    let focused: Bool
    let radius: CGFloat
    @Environment(\.workspaceTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let focus = theme.customAccent?.readable(dark: scheme == .dark).color ?? Color.warmAccent.opacity(0.65)
        return content.textFieldStyle(.plain).padding(.horizontal, 12).padding(.vertical, 10)
            .background(Color.primary.opacity(0.038), in: shape)
            .overlay(shape.strokeBorder(focused ? focus : Color.primary.opacity(0.1),
                                        lineWidth: focused ? 1.4 : 1).allowsHitTesting(false))
    }
}

struct SheetHeading: View {
    let icon: String
    let title: String
    var detail = ""
    @Environment(\.workspaceTheme) private var theme

    var body: some View {
        let accent = theme.customAccent == nil ? Color.warmAccent : theme.color
        HStack(spacing: 13) {
            Image(systemName: icon).font(.system(size: 19, weight: .medium)).frame(width: 43, height: 43)
                .foregroundStyle(accent)
                .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 19, weight: .semibold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                if !detail.isEmpty {
                    Text(detail).font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }
}
