import SwiftUI

struct PullRequestIcon: View {
    var size: CGFloat = 16

    var body: some View {
        Path { path in
            for point in [CGPoint(x: 5, y: 5), CGPoint(x: 5, y: 19), CGPoint(x: 19, y: 19)] {
                path.addEllipse(in: CGRect(x: point.x - 2.5, y: point.y - 2.5, width: 5, height: 5))
            }
            path.move(to: CGPoint(x: 5, y: 7.5))
            path.addLine(to: CGPoint(x: 5, y: 16.5))
            path.move(to: CGPoint(x: 19, y: 12))
            path.addLine(to: CGPoint(x: 19, y: 8))
            path.addQuadCurve(to: CGPoint(x: 16, y: 5), control: CGPoint(x: 19, y: 5))
            path.addLine(to: CGPoint(x: 12, y: 5))
            path.move(to: CGPoint(x: 15, y: 2))
            path.addLine(to: CGPoint(x: 12, y: 5))
            path.addLine(to: CGPoint(x: 15, y: 8))
        }
        .stroke(style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
        .frame(width: 24, height: 24).scaleEffect(size / 24)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
