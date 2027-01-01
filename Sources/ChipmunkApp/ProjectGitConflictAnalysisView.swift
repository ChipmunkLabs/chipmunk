import SwiftUI

/// Displays exact staged inputs and the disposable textual merge candidate.
/// Unresolved conflict markers are never interpreted as resolution approval.
struct ProjectGitConflictAnalysisSheet: View {
    let analysis: ProjectGitChanges.ConflictAnalysis
    @Binding var copying: Bool
    @Binding var issue: String?
    @Binding var notice: String?
    let copyCandidate: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var page = Page.candidate
    @State private var selectedRegion: Int?
    @State private var fullCandidate = false

    private enum Page: String, CaseIterable {
        case candidate = "Candidate", base = "Base", ours = "Ours", theirs = "Theirs"
    }
    private var preview: ProjectGitMergePreview { analysis.preview }
    private var region: ProjectGitMergePreview.Region? { preview.regions.first { $0.id == selectedRegion } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SheetHeading(icon: "arrow.triangle.branch", title: "Three-way conflict analysis", detail: analysis.row.path)
            Label(preview.clean ? "Textual merge simulation produced a clean candidate" : "\(preview.regions.count) unresolved text conflict " + (preview.regions.count == 1 ? "region" : "regions"),
                  systemImage: preview.clean ? "checkmark.seal" : "exclamationmark.triangle")
                .font(.callout.weight(.semibold)).foregroundStyle(preview.clean ? Color.primary : Color.orange)
            Text("Git merge-file ran twice using only three exact unmerged index blobs in a private disposable tree. The candidate is not a real merge result or a semantic correctness check. It does not include your working-file edits, filters, merge drivers, or repository-specific settings. Nothing was applied, staged or marked resolved.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            stageSummary
            HStack {
                Picker("Analysis view", selection: $page) {
                    ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 470)
                Spacer()
                if page == .candidate, !preview.regions.isEmpty {
                    Toggle("Full candidate", isOn: $fullCandidate).toggleStyle(.checkbox).font(.caption)
                }
            }
            if page == .candidate {
                if preview.regions.isEmpty || fullCandidate {
                    sourceScroll(preview.text)
                } else {
                    HSplitView {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Conflict regions").font(.caption.weight(.semibold))
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 5) {
                                    ForEach(Array(preview.regions.enumerated()), id: \.element.id) { offset, region in
                                        let active = selectedRegion == region.id
                                        Button { selectedRegion = region.id } label: {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text("Region \(offset + 1)").font(.callout.weight(active ? .semibold : .regular)).foregroundStyle(Color.primary)
                                                Text("Lines \(region.firstLine)–\(region.lastLine)").font(.caption2).foregroundStyle(Color.readableSecondary)
                                            }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                                             .background(active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
                                             .overlay(RoundedRectangle(cornerRadius: 7).stroke(active ? Color.accentColor.opacity(0.5) : Color.clear, lineWidth: 1))
                                             .contentShape(Rectangle())
                                        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                                    }
                                }.padding(4)
                            }.background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8))
                        }.frame(minWidth: 180, idealWidth: 220, maxWidth: 260)
                        VStack(alignment: .leading, spacing: 4) {
                            if let region {
                                Text("Exact generated marker range and surrounding lines").font(.caption2).foregroundStyle(.secondary)
                                sourceScroll(preview.excerpt(region))
                            } else {
                                Text("Select a marked region.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }.frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            } else {
                sourceScroll(String(decoding: source(for: page), as: UTF8.self))
            }
            Text(verbatim: "Candidate SHA-256: " + preview.sha256 + " · " + preview.candidate.count.formatted() + " bytes")
                .font(.caption2.monospaced()).textSelection(.enabled)
            if !preview.clean {
                Text("The candidate contains unresolved conflict markers. Do not treat or paste it as a resolved source file.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let issue { Text(verbatim: issue).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
            if let notice { Label(notice, systemImage: "checkmark.circle").font(.caption).foregroundStyle(Color.readableSecondary) }
            HStack {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet)).disabled(copying)
                Spacer()
                if copying { ProgressView().controlSize(.small) }
                Button(preview.clean ? "Recheck and copy candidate" : "Recheck and copy marked candidate", action: copyCandidate)
                    .buttonStyle(ActionStyle(.secondary)).disabled(copying)
            }
        }.padding(20).frame(width: 960, height: 700)
            .onAppear { selectedRegion = preview.regions.first?.id }
    }

    private var stageSummary: some View {
        HStack(alignment: .top, spacing: 8) {
            stage("Base", id: analysis.row.conflict?.base?.oid, bytes: analysis.base.count)
            stage("Ours", id: analysis.row.conflict?.ours?.oid, bytes: analysis.ours.count)
            stage("Theirs", id: analysis.row.conflict?.theirs?.oid, bytes: analysis.theirs.count)
        }.padding(8).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
    }

    private func stage(_ title: String, id: String?, bytes: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title + " · " + bytes.formatted() + " bytes").font(.caption.weight(.semibold))
            Text(verbatim: id ?? "—").font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func source(for page: Page) -> Data {
        switch page { case .candidate: return preview.candidate; case .base: return analysis.base; case .ours: return analysis.ours; case .theirs: return analysis.theirs }
    }

    private func sourceScroll(_ text: String) -> some View {
        ScrollView([.vertical, .horizontal]) {
            Text(verbatim: text.isEmpty ? "(empty text)" : text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                .fixedSize(horizontal: true, vertical: false).frame(maxWidth: .infinity, alignment: .topLeading).padding(9)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }
}
