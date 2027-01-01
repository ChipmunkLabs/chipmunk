import SwiftUI

/// Small shared presentation components keep the ordinary Git workspace
/// labels and its synthetic layout fixture on the exact same view path.
struct ProjectGitHistoryNoMatchesView: View {
    let partial: Bool
    let clear: () -> Void

    static let title = "No matching commits"
    static let clearTitle = "Clear search"
    static let clearAccessibility = "Clear commit search"
    static func explanation(partial: Bool) -> String {
        "Try a different commit subject, author or ID." + (partial ? " Only the displayed local history is searched." : "")
    }

    var body: some View {
        VStack(spacing: 9) {
            Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(Color.readableSecondary).accessibilityHidden(true)
            Text(Self.title).font(.headline).accessibilityAddTraits(.isHeader)
            Text(Self.explanation(partial: partial)).font(.callout).foregroundStyle(Color.readableSecondary).multilineTextAlignment(.center)
            Button(Self.clearTitle, action: clear).buttonStyle(ActionStyle(.secondary, compact: true))
                .accessibilityLabel(Self.clearAccessibility)
        }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ProjectGitCompareSideSummary: View {
    enum Side: String { case left = "left", right = "right" }
    let side: Side
    let name: String
    let count: UInt64

    var title: String { "Only in \(side.rawValue) snapshot" }
    var spokenSummary: String {
        "\(side.rawValue.capitalized) snapshot, \(name), \(count.formatted()) unique " + (count == 1 ? "commit" : "commits")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.semibold))
            Text(verbatim: name).font(.caption2).foregroundStyle(Color.readableSecondary).lineLimit(1).truncationMode(.middle)
            Text(count.formatted()).font(.title2.monospacedDigit().weight(.semibold))
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: spokenSummary))
    }
}

struct ProjectGitCompareSwapButton: View {
    let enabled: Bool
    let action: () -> Void
    static let accessibilityTitle = "Swap left and right snapshots"
    var body: some View {
        Button(action: action) { Image(systemName: "arrow.left.arrow.right") }
            .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!enabled)
            .help(Self.accessibilityTitle).accessibilityLabel(Self.accessibilityTitle)
    }
}

struct ProjectGitCompareDoneButton: View {
    let action: () -> Void
    static let title = "Done"
    static let accessibilityTitle = "Close Git workspace"
    var body: some View {
        Button(Self.title, action: action).buttonStyle(ActionStyle(.quiet)).keyboardShortcut(.cancelAction)
            .help(Self.accessibilityTitle).accessibilityLabel(Self.accessibilityTitle)
    }
}
