import SwiftUI

/// Recovery-only presentation. The stale lease must never offer Preview,
/// Suggest, Apply, or a write to another source. Copy is an explicit
/// callback to the current draft text, not an output route or approval.
struct CodingStaleWorkingCopyView: View {
    let path: String?
    let reason: String?
    let cancel: () -> Void
    let copy: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetHeading(icon: "exclamationmark.shield", title: "Working copy is no longer current",
                         detail: path ?? "Original source unavailable")
            Text(reason ?? "The active source, project or conversation changed.")
                .font(.callout.weight(.medium)).foregroundStyle(Color.warmAccent)
            Text("This draft cannot be sent to a model, previewed against a different file or applied. Copy your working text, then reopen the original source to review it again.")
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            HStack {
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Copy working copy", action: copy).buttonStyle(ActionStyle(.primary))
                    .accessibilityIdentifier("coding-stale-copy")
            }
        }
    }
}
