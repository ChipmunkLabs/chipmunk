import SwiftUI

/// Draw in the surrounding foreground color so the acorn works at sidebar
/// size, in selected rows, and in both appearances.
struct MiniChipsIcon: View {
    var size: CGFloat = 17

    var body: some View {
        Path { shape in
            // Short bent stem and a domed cap.
            shape.move(to: CGPoint(x: 10.7, y: 5))
            shape.addQuadCurve(to: CGPoint(x: 13.1, y: 0.6), control: CGPoint(x: 10.8, y: 2.1))
            shape.addCurve(to: CGPoint(x: 14.8, y: 2.3),
                           control1: CGPoint(x: 14.4, y: -0.3), control2: CGPoint(x: 16, y: 1.3))
            shape.addQuadCurve(to: CGPoint(x: 13.2, y: 5), control: CGPoint(x: 13.4, y: 3.4))
            shape.addCurve(to: CGPoint(x: 21.8, y: 10.8),
                           control1: CGPoint(x: 18.2, y: 5.2), control2: CGPoint(x: 21.8, y: 7.4))
            shape.addQuadCurve(to: CGPoint(x: 20, y: 12), control: CGPoint(x: 21.8, y: 12))
            shape.addLine(to: CGPoint(x: 4, y: 12))
            shape.addQuadCurve(to: CGPoint(x: 2.2, y: 10.8), control: CGPoint(x: 2.2, y: 12))
            shape.addCurve(to: CGPoint(x: 10.7, y: 5),
                           control1: CGPoint(x: 2.2, y: 7.4), control2: CGPoint(x: 5.9, y: 5.2))
            shape.closeSubpath()

            // A sliver of negative space separates the nut from its cap.
            shape.move(to: CGPoint(x: 4.4, y: 13.8))
            shape.addLine(to: CGPoint(x: 19.6, y: 13.8))
            shape.addCurve(to: CGPoint(x: 13.4, y: 22.3),
                           control1: CGPoint(x: 19.2, y: 19), control2: CGPoint(x: 17, y: 21))
            shape.addQuadCurve(to: CGPoint(x: 12, y: 23.7), control: CGPoint(x: 12.5, y: 22.7))
            shape.addQuadCurve(to: CGPoint(x: 10.6, y: 22.3), control: CGPoint(x: 11.5, y: 22.7))
            shape.addCurve(to: CGPoint(x: 4.4, y: 13.8),
                           control1: CGPoint(x: 7, y: 21), control2: CGPoint(x: 4.8, y: 19))
            shape.closeSubpath()
        }
        .fill()
        .frame(width: 24, height: 24)
        .rotationEffect(.degrees(24))
        .scaleEffect(size / 24)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
