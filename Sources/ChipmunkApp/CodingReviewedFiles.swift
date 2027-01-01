import SwiftUI

/// The role and exact bytes stay together. A starter's short example is
/// shown only after the ordinary source review has validated its template.
struct CodingReviewedFiles: View {
    let draft: CodingWorkflowDraft
    let practice: StarterRepair?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let practice {
                Label(practice.title, systemImage: practice.symbol).font(.title2.weight(.semibold))
                Text(practice.example).font(.body)
                DisclosureGroup("Full goal and constraints") { question }
            } else {
                Text("Goal").font(.headline)
                question
            }
            if draft.mode == .verifyOnly {
                Label("Verification only. All selected sources must stay unchanged. No edits or model requests.",
                      systemImage: "lock").font(.callout).foregroundStyle(Color.readableSecondary)
            }
            let sources = draft.selection.files
            let references = draft.protectedSources.files
            if sources.count == 1, let file = sources.first,
               references.count == 1, let tests = references.first {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        snapshot(file, protected: false, single: true).frame(minWidth: 375)
                        snapshot(tests, protected: true, single: true).frame(minWidth: 400)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        snapshot(file, protected: false, single: true)
                        snapshot(tests, protected: true, single: true)
                    }
                }
            } else {
                ForEach(sources) { file in snapshot(file, protected: false, single: sources.count == 1) }
                ForEach(references) { file in snapshot(file, protected: true, single: false) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var question: some View {
        Text(verbatim: draft.selection.question).font(.callout).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func snapshot(_ file: ProjectFile, protected: Bool, single: Bool) -> some View {
        let locked = protected || draft.mode == .verifyOnly
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(protected ? "Protected" : locked ? "Read only" : "Editable",
                      systemImage: locked ? "lock" : "pencil").font(.callout.weight(.semibold))
                Spacer()
                Text("\(file.byteCount) bytes").font(.caption).foregroundStyle(Color.readableSecondary)
            }
            if single && file.byteCount <= 650 && file.text.split(separator: "\n", omittingEmptySubsequences: false).count <= 18 {
                Text(verbatim: file.id).font(.system(.callout, design: .monospaced).weight(.medium)).textSelection(.enabled)
                Divider()
                bytes(file)
            } else {
                DisclosureGroup { bytes(file) } label: { Text(verbatim: file.id).font(.callout.monospaced()) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading).padding(13)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.09)))
    }

    private func bytes(_ file: ProjectFile) -> some View {
        Text(verbatim: file.text).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
}
