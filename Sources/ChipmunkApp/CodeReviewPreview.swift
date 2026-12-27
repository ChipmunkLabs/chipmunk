import SwiftUI

struct CodeReviewPreview: View {
    let back: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { bounds in
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Code Review").font(.system(size: 14, weight: .medium))
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, 8)
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                        Text("Search or paste a PR link").lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12).frame(height: 36)
                    .background(Color.primary.opacity(0.07), in: Capsule())
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("Search is coming soon")
                    Spacer()
                }
                .padding(.horizontal, 8).padding(.top, 14)
                .frame(width: min(286, max(216, bounds.size.width * 0.36)))
                Divider()
                VStack(spacing: 11) {
                    PullRequestIcon(size: 27).foregroundStyle(Color.readableSecondary).padding(.bottom, 6)
                    Text("Code Review").font(.system(size: 16, weight: .medium))
                    Text("Pull request reviews are coming soon.")
                        .foregroundStyle(Color.readableSecondary)
                }
                .multilineTextAlignment(.center).padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topTrailing) {
                    Button(action: back) {
                        Image(systemName: "xmark").frame(width: 28, height: 28)
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Close Code Review")
                    .help("Back to chat (Esc)").padding(8)
                }
            }
            .background(scheme == .dark ? Color(white: 0.097) : Color(white: 0.988))
        }
    }
}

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
