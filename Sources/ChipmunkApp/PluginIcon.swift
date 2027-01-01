import SwiftUI

extension WorkspacePlugin {
    var symbol: String {
        switch self {
        case .gmail: return "envelope"
        case .slack: return "number"
        case .github: return "chevron.left.forwardslash.chevron.right"
        case .linear: return "checklist"
        case .sentry: return "exclamationmark.triangle"
        case .context7: return "books.vertical"
        case .brave: return "globe"
        }
    }

    var icon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 11).fill(Color.white)
            switch self {
            case .gmail:
                Canvas { context, _ in
                    func stroke(_ points: [CGPoint], _ color: Color) {
                        var path = Path()
                        path.addLines(points)
                        context.stroke(path, with: .color(color),
                                       style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    }
                    let l = CGPoint(x: 3, y: 6), r = CGPoint(x: 25, y: 6)
                    stroke([CGPoint(x: 3, y: 22), l], Color(red: 0.26, green: 0.52, blue: 0.96))
                    stroke([CGPoint(x: 25, y: 22), r], Color(red: 0.2, green: 0.66, blue: 0.33))
                    stroke([l, CGPoint(x: 14, y: 14.5), r], Color(red: 0.92, green: 0.26, blue: 0.21))
                    stroke([l, CGPoint(x: 4.2, y: 7)], Color(red: 0.75, green: 0.14, blue: 0.12))
                    stroke([r, CGPoint(x: 23.8, y: 7)], Color(red: 0.98, green: 0.73, blue: 0.02))
                }
                .frame(width: 28, height: 28)
            case .slack:
                ForEach(0..<4) { i in
                    ZStack {
                        Capsule().frame(width: 12, height: 5.5).offset(x: -7, y: -3.5)
                        UnevenPetal().frame(width: 5.5, height: 5.5).offset(x: -3.5, y: -10.2)
                    }
                    .foregroundStyle([Color(red: 0.21, green: 0.76, blue: 0.95),
                                      Color(red: 0.18, green: 0.71, blue: 0.49),
                                      Color(red: 0.94, green: 0.68, blue: 0.19),
                                      Color(red: 0.89, green: 0.11, blue: 0.36)][i])
                    .rotationEffect(.degrees(Double(i * 90)))
                }
            case .github:
                Canvas { context, _ in
                    var mark = Path(ellipseIn: CGRect(x: 0, y: 0, width: 28, height: 28))
                    mark.move(to: CGPoint(x: 10, y: 28))
                    mark.addLine(to: CGPoint(x: 10, y: 24))
                    mark.addCurve(to: CGPoint(x: 4, y: 19), control1: CGPoint(x: 6, y: 25), control2: CGPoint(x: 7, y: 21))
                    mark.addCurve(to: CGPoint(x: 10.5, y: 22), control1: CGPoint(x: 7, y: 18), control2: CGPoint(x: 7, y: 23))
                    mark.addLine(to: CGPoint(x: 11.5, y: 20))
                    mark.addCurve(to: CGPoint(x: 6.4, y: 10), control1: CGPoint(x: 6, y: 19.5), control2: CGPoint(x: 3.5, y: 15))
                    mark.addQuadCurve(to: CGPoint(x: 6.8, y: 5.8), control: CGPoint(x: 5.8, y: 8))
                    mark.addQuadCurve(to: CGPoint(x: 11, y: 7.6), control: CGPoint(x: 9, y: 6.2))
                    mark.addQuadCurve(to: CGPoint(x: 17, y: 7.6), control: CGPoint(x: 14, y: 6.7))
                    mark.addQuadCurve(to: CGPoint(x: 21.2, y: 5.8), control: CGPoint(x: 19, y: 6.2))
                    mark.addQuadCurve(to: CGPoint(x: 21.6, y: 10), control: CGPoint(x: 22.2, y: 8))
                    mark.addCurve(to: CGPoint(x: 16.5, y: 20), control1: CGPoint(x: 24.5, y: 15), control2: CGPoint(x: 22, y: 19.5))
                    mark.addQuadCurve(to: CGPoint(x: 18, y: 23), control: CGPoint(x: 18, y: 21))
                    mark.addLine(to: CGPoint(x: 18, y: 28))
                    mark.closeSubpath()
                    context.fill(mark, with: .color(.black), style: FillStyle(eoFill: true))
                }
                .frame(width: 28, height: 28)
            case .linear:
                ZStack {
                    Color(red: 0.36, green: 0.39, blue: 0.92)
                    ForEach(0..<3) { i in
                        Rectangle().fill(Color.white).frame(width: 40, height: 1.7)
                            .offset(y: CGFloat(3 + i * 4)).rotationEffect(.degrees(45))
                    }
                }.frame(width: 26, height: 26).clipShape(Circle())
            case .sentry:
                Path { mark in
                    mark.move(to: CGPoint(x: 2, y: 24))
                    mark.addLine(to: CGPoint(x: 5, y: 19))
                    mark.addQuadCurve(to: CGPoint(x: 8, y: 24), control: CGPoint(x: 7.6, y: 20.5))
                    mark.addLine(to: CGPoint(x: 13, y: 24))
                    mark.addQuadCurve(to: CGPoint(x: 7.5, y: 14.5), control: CGPoint(x: 12.6, y: 18))
                    mark.addLine(to: CGPoint(x: 10, y: 10))
                    mark.addQuadCurve(to: CGPoint(x: 18, y: 24), control: CGPoint(x: 18, y: 14.5))
                    mark.addLine(to: CGPoint(x: 27, y: 24))
                    mark.addLine(to: CGPoint(x: 14.5, y: 3))
                    mark.addLine(to: CGPoint(x: 12.6, y: 6))
                }
                .stroke(Color(red: 0.3, green: 0.16, blue: 0.5),
                        style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                .frame(width: 29, height: 28)
            case .brave:
                Image(systemName: "globe.americas.fill")
                    .font(.system(size: 26, weight: .semibold)).foregroundStyle(.orange)
            case .context7:
                Image(systemName: "books.vertical.fill")
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundStyle(Color(red: 0, green: 0.55, blue: 0.38))
            }
        }
        .frame(width: 42, height: 42)
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.black.opacity(0.08)))
        .accessibilityHidden(true)
    }
}

private struct UnevenPetal: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path(ellipseIn: rect)
        p.addRect(CGRect(x: rect.midX, y: rect.midY, width: rect.width / 2, height: rect.height / 2))
        return p
    }
}
