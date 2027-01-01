import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Shows the actual verified export bytes, not a converted Code Review
/// display patch. The owning Git view revalidates the exact snapshot after
/// the user selects a destination and compares the complete output bytes.
enum ProjectGitExportKind { case patch, checkpoint }

struct ProjectGitPatchExportSheet: View {
    let review: ProjectGitPatchReview
    @Binding var saving: Bool
    @Binding var issue: String?
    let choose: (URL, ProjectGitExportKind) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var details = false
    @State private var archiveBytes: Int?
    @State private var measured = false

    private var fullSourceBytes: Int {
        review.patch.changes.reduce(0) { $0 + ($1.before?.bytes.count ?? 0) + ($1.after?.bytes.count ?? 0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SheetHeading(icon: "doc.badge.arrow.up", title: "Export verified patch", detail: review.title)
            Text(verbatim: review.context).font(.caption.monospaced()).textSelection(.enabled)
            Label("Verified in a disposable local tree by checking and applying the exact patch, then comparing every selected result byte and executable bit.", systemImage: "checkmark.seal")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            Text("The patch is unencrypted source text. It was never applied to your real repository. Apply it only to the matching reviewed raw base; Git filters or other changes in another repository may affect applicability.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("\(review.patch.paths.count) paths · \(review.patch.data.count.formatted()) bytes").font(.caption.weight(.semibold))
                    Spacer()
                    Button("Copy verification summary") {
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(review.manifest, forType: .string)
                    }.buttonStyle(ActionStyle(.quiet, compact: true))
                }
                Text(verbatim: "SHA-256: " + review.patch.digest).font(.caption2.monospaced()).textSelection(.enabled)
                DisclosureGroup("Exact base/target object IDs and verification details", isExpanded: $details) {
                    ScrollView {
                        Text(verbatim: review.manifest).font(.caption2.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 115).padding(.top, 4)
                }.font(.caption)
            }.padding(9).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
            Text("Raw patch preview · the saved bytes are exact even if the text renderer visually normalizes line endings.")
                .font(.caption2).foregroundStyle(.secondary)
            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: review.patch.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading).fixedSize(horizontal: true, vertical: false).padding(8)
            }.background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8)).frame(maxHeight: .infinity)
            Text("Save a .patch, or a portable review checkpoint containing COMPLETE before and after contents of all selected files. Both formats are unencrypted source text and private mode 0600. Existing files are never overwritten. Review checkpoints open only for offline replay, not applying to a project.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let archiveBytes {
                Text("Full checkpoint includes \(fullSourceBytes.formatted()) bytes of complete before/after source · \(archiveBytes.formatted()) bytes saved.")
                    .font(.caption2).foregroundStyle(.secondary)
            } else if measured {
                Text("Full checkpoint exceeds its safe source or 4 MiB archive limit. Choose fewer paths or save the verified patch alone.")
                    .font(.caption2).foregroundStyle(.orange)
            }
            if let issue { Text(verbatim: issue).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet)).disabled(saving)
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("Save full review checkpoint…") { selectLocation(.checkpoint) }
                    .buttonStyle(ActionStyle(.secondary)).disabled(saving || archiveBytes == nil)
                Button("Save verified patch…") { selectLocation(.patch) }
                    .buttonStyle(ActionStyle(.primary)).disabled(saving)
            }
        }.padding(20).frame(width: 900, height: 650)
         .task(id: review.id) {
            archiveBytes = try? ProjectGitReviewCheckpoint.capture(review).archivedBytes.count
            measured = true
         }
    }

    private func selectLocation(_ kind: ProjectGitExportKind) {
        let suffix = kind == .patch ? "patch" : ProjectGitReviewCheckpoint.fileExtension
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: suffix) ?? .data]
        panel.nameFieldStringValue = "Chipmunk reviewed." + suffix
        panel.prompt = kind == .patch ? "Export verified patch" : "Export complete before/after checkpoint"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        choose(url, kind)
    }
}
