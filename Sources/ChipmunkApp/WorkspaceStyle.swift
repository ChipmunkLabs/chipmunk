import SwiftUI

extension Color {
    static let readableSecondary = Color.primary.opacity(0.68)
    static let readablePlaceholder = Color.primary.opacity(0.58)
    static let warmAccent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.99, green: 0.72, blue: 0.38, alpha: 1)
            : NSColor(srgbRed: 0.70, green: 0.35, blue: 0.10, alpha: 1)
    })
}

struct WorkspaceBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if scheme == .dark {
                Color(red: 0.115, green: 0.115, blue: 0.12)
            } else {
                Color(red: 0.988, green: 0.985, blue: 0.978)
            }
        }
        .ignoresSafeArea()
    }
}

/// Give controls a system glass backdrop without tinting their contents.
/// Keep text and focus indicators legible with Reduce Transparency enabled.
struct GlassSurface: View {
    let radius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    var body: some View {
        if opaque {
            shape.fill(Color(nsColor: .controlBackgroundColor))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.22)))
        } else {
            translucent
        }
    }

    @ViewBuilder private var translucent: some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            Color.clear.glassEffect(.regular, in: shape)
        } else {
            material
        }
        #else
        material
        #endif
    }

    private var material: some View {
        shape.fill(.regularMaterial)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(scheme == .dark ? 0.22 : 0.07), radius: 10, y: 3)
    }
}

struct WorkspaceButtonStyle: ButtonStyle {
    var radius: CGFloat = 9

    func makeBody(configuration: Configuration) -> some View {
        LabelView(configuration: configuration, radius: radius)
    }

    private struct LabelView: View {
        let configuration: ButtonStyle.Configuration
        let radius: CGFloat
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            configuration.label
                .contentShape(shape)
                .background(shape.fill(Color.primary.opacity(
                    configuration.isPressed ? 0.12 : (hovering && enabled ? 0.065 : 0)
                )))
                .opacity(enabled ? 1 : 0.5)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: hovering)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}

/// Use the supplied full-color artwork at every size, independent of theme.
struct ChipmunkMark: View {
    private static let artwork = Bundle.module.url(forResource: "Chipmunk", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        GeometryReader { bounds in
            if let artwork = Self.artwork {
                Image(nsImage: artwork)
                    .renderingMode(.original)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: bounds.size.width * 0.235, style: .continuous))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
