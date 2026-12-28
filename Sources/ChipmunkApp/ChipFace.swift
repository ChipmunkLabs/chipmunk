import SwiftUI

/// Yaw and pitch in radians. The portrait stays fixed while the facial
/// features turn together on the surface of an ellipsoid.
struct ChipFacing: Equatable {
    var yaw: CGFloat
    var pitch: CGFloat

    init(toward point: CGPoint?, in frame: CGRect) {
        let dx = (point?.x ?? frame.midX) - frame.midX
        let dy = (point?.y ?? frame.midY) - frame.midY
        let depth = max(frame.width * 0.86, 1)
        let distance = sqrt(dx * dx + dy * dy + depth * depth)
        yaw = 0.47 * dx / distance
        pitch = 0.28 * dy / distance
    }

    // The artwork has a 448-point design grid. Rotate around its pitch
    // axis, then yaw. Depth controls foreshortening of the far eye.
    func project(x: CGFloat, latitude: CGFloat, radius: CGFloat = 1) -> (point: CGPoint, depth: CGFloat) {
        let r = sqrt(1 - x * x)
        let z = r * cos(latitude + pitch)
        let horizontal = x * cos(yaw) + z * sin(yaw)
        let vertical = r * sin(latitude + pitch)
        return (CGPoint(x: 228 + radius * 156 * horizontal, y: 254 + radius * 143 * vertical),
                z * cos(yaw) - x * sin(yaw))
    }
}

struct ChipFace: View, Animatable {
    static let fur = Bundle.module.url(forResource: "ChipFur", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }

    var facing: ChipFacing
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(facing.yaw, facing.pitch) }
        set { facing.yaw = newValue.first; facing.pitch = newValue.second }
    }

    var body: some View {
        if let fur = Self.fur {
            Canvas { context, size in
                context.scaleBy(x: size.width / 448, y: size.height / 448)
                context.draw(Image(nsImage: fur), in: CGRect(x: 0, y: 0, width: 448, height: 448))
                // Keep the fur's alpha, including the soft edge at the crown.
                context.blendMode = .sourceAtop
                for side: CGFloat in [-1, 1] {
                    drawCheek(side, in: context)
                    drawStripe(side, in: context)
                    drawEye(side, in: context)
                }
                drawNose(in: context)
            }
        } else {
            GeometryReader { frame in
                ChipPortrait(size: min(frame.size.width, frame.size.height))
            }
        }
    }

    private func drawCheek(_ side: CGFloat, in context: GraphicsContext) {
        let cheek = facing.project(x: side * 0.64, latitude: 0.27)
        var brush = context
        // The head and tail overlap on the left. Keep the markings on the head.
        brush.clip(to: Path(ellipseIn: CGRect(x: 61, y: 116, width: 336, height: 330)))
        brush.translateBy(x: cheek.point.x, y: cheek.point.y)
        brush.scaleBy(x: 0.2 + 0.8 * cheek.depth, y: 1)
        brush.addFilter(.blur(radius: 3))
        let shape = Path(ellipseIn: CGRect(x: -76, y: -58, width: 152, height: 116))
        brush.fill(shape, with: .radialGradient(
            Gradient(colors: [.white.opacity(0.77), Color(red: 1, green: 0.95, blue: 0.87).opacity(0.57)]),
            center: CGPoint(x: 0, y: -30), startRadius: 10, endRadius: 84))
    }

    /// Trace each tapered stripe over the curved brow.
    private func drawStripe(_ side: CGFloat, in context: GraphicsContext) {
        var brush = context
        brush.addFilter(.blur(radius: 1.1))
        var outline = Path()
        for edge: CGFloat in [-1, 1] {
            for step in 0...16 {
                let u = edge < 0 ? CGFloat(step) / 16 : 1 - CGFloat(step) / 16
                let t = sin(u * .pi / 2)
                let halfWidth = 0.074 * sqrt(1 - pow(t, 4))
                let x = side * (0.12 - 0.025 * t * t) + edge * halfWidth
                let latitude = (-CGFloat.pi / 2 - facing.pitch) * (1 - t) - 0.39 * t
                let point = facing.project(x: x, latitude: latitude).point
                if outline.isEmpty { outline.move(to: point) } else { outline.addLine(to: point) }
            }
        }
        outline.closeSubpath()
        brush.fill(outline, with: .color(Color(red: 0.33, green: 0.12, blue: 0.04).opacity(0.74)))
    }

    private func drawEye(_ side: CGFloat, in context: GraphicsContext) {
        let eye = facing.project(x: side * 0.392, latitude: -0.185)
        var brush = context
        brush.translateBy(x: eye.point.x, y: eye.point.y)
        brush.scaleBy(x: 0.38 + 0.68 * eye.depth, y: 1)
        let shape = Path(ellipseIn: CGRect(x: -19, y: -26, width: 38, height: 52))
        brush.drawLayer { layer in
            layer.addFilter(.shadow(color: .black.opacity(0.35), radius: 1.3, y: 0.6))
            layer.fill(shape, with: .radialGradient(
                Gradient(colors: [Color(red: 0.24, green: 0.17, blue: 0.14),
                                  Color(red: 0.065, green: 0.035, blue: 0.02),
                                  Color(red: 0.28, green: 0.15, blue: 0.065)]),
                center: CGPoint(x: 3, y: -18), startRadius: 0, endRadius: 48))
        }
        brush.fill(Path(ellipseIn: CGRect(x: -1, y: -21, width: 15, height: 17)), with: .color(.white.opacity(0.36)))
        brush.fill(Path(ellipseIn: CGRect(x: 3, y: -20, width: 10, height: 11)), with: .color(.white))
    }

    private func drawNose(in context: GraphicsContext) {
        let nose = facing.project(x: 0, latitude: -0.045, radius: 1.12)
        var brush = context
        brush.translateBy(x: nose.point.x, y: nose.point.y)
        brush.scaleBy(x: cos(facing.yaw), y: 1)
        var shape = Path()
        shape.move(to: CGPoint(x: 0, y: 11))
        shape.addCurve(to: CGPoint(x: 0, y: -10), control1: CGPoint(x: -13, y: 11), control2: CGPoint(x: -24, y: -10))
        shape.addCurve(to: CGPoint(x: 0, y: 11), control1: CGPoint(x: 24, y: -10), control2: CGPoint(x: 13, y: 11))
        brush.addFilter(.shadow(color: .black.opacity(0.3), radius: 1, y: 1))
        brush.fill(shape, with: .radialGradient(
            Gradient(colors: [Color(red: 0.74, green: 0.51, blue: 0.41),
                              Color(red: 0.41, green: 0.19, blue: 0.09),
                              Color(red: 0.22, green: 0.09, blue: 0.04)]),
            center: CGPoint(x: 3, y: -7), startRadius: 0, endRadius: 18))
    }
}
