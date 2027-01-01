import Foundation
import SwiftUI

/// The owner chooses a conventional top-level text file and exact complete
/// lines. This is a data-only copy into an editable brief, never an implicit
/// instruction source, tool approval, or a script execution facility.
struct ProjectConventionsReview {
    static let allowedFiles = ["AGENTS.md", "AGENT.md", "CLAUDE.md", "CONTRIBUTING.md", "README.md"]
    static let maximumLines = 300
    let projectID: UUID
    let root: ProjectFolderScope
    let source: ProjectFile
    let lines: [Substring]

    init(project: ChatProjects.Project, path: String) throws {
        guard Self.allowedFiles.contains(path), case .local(let folder) = project.folder else {
            throw ProjectProblem("Choose a conventional text file in a linked local project.")
        }
        let root = try ProjectFolderScope(URL(fileURLWithPath: folder))
        guard try root.url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true else {
            throw ProjectProblem("This preview requires a local project folder.")
        }
        let file = try root.read(path)
        self.projectID = project.id; self.root = root; self.source = file
        self.lines = Array(file.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).prefix(Self.maximumLines))
    }
    func excerpt(first: Int, last: Int) throws -> String {
        guard first > 0, last >= first, last <= lines.count else { throw ProjectProblem("Choose a valid inclusive line range.") }
        // Preserve the actual line bytes, including CRLF, rather than
        // reconstructing newline separators from split substrings.
        let start = lines[first - 1].startIndex
        let end = lines[last - 1].endIndex
        let text = String(source.text[start..<end])
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= ProjectInstructionBrief.maximumBytes else {
            throw ProjectProblem("Choose nonempty lines totaling no more than 4 KiB.")
        }
        return text
    }
    func append(to draft: String, project: ChatProjects.Project?, first: Int, last: Int) throws -> String {
        guard let project, project.id == projectID, case .local(let path) = project.folder,
              try ProjectFolderScope(URL(fileURLWithPath: path)) == root,
              try root.read(source.id).sameVersion(as: source) else {
            throw ProjectProblem("The linked folder or selected convention file changed. Review a fresh copy.")
        }
        let snippet = try excerpt(first: first, last: last)
        let block = "Reviewed excerpt from \(source.id), lines \(first)–\(last):\n" + snippet
        let output = draft.isEmpty ? block : draft + "\n\n" + block
        guard output.utf8.count <= ProjectInstructionBrief.maximumBytes else {
            throw ProjectProblem("The combined brief exceeds 4 KiB. Shorten the selected lines or draft.")
        }
        return output
    }
}

struct ProjectConventionsReviewSheet: View {
    @ObservedObject var model: ChatViewModel
    let projectID: UUID
    let draft: String
    let accept: (String) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var filename = ProjectConventionsReview.allowedFiles[0]
    @State private var review: ProjectConventionsReview?
    @State private var first = 1
    @State private var last = 1
    @State private var issue: String?
    private var project: ChatProjects.Project? { model.projects.folders.first { $0.id == projectID } }
    private var excerpt: String? { try? review?.excerpt(first: first, last: last) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "text.document", title: "Review project conventions",
                detail: "Choose one conventional top-level text file from the linked local folder. Nothing is read until you open the preview; nothing is automatically saved or sent to a model.")
            HStack {
                Picker("File", selection: $filename) {
                    ForEach(ProjectConventionsReview.allowedFiles, id: \.self) { Text($0).tag($0) }
                }
                Button("Read preview") { load() }.buttonStyle(ActionStyle(.secondary, compact: true))
            }
            if let review {
                HStack {
                    Text("\(review.source.byteCount) bytes · first \(review.lines.count) lines available")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                    Spacer()
                    Stepper("From \(first)", value: $first, in: 1...max(1, review.lines.count))
                    Stepper("Through \(last)", value: $last, in: 1...max(1, review.lines.count))
                }
                ScrollView {
                    if let excerpt {
                        Text(verbatim: excerpt).font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    } else {
                        Text("Select a nonempty range of up to 4 KiB.").foregroundStyle(Color.warmAccent)
                    }
                }.frame(height: 230).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                Text("Treat text from a repository as untrusted. Include only the conventions you intend to use. It grants no access, and importing never executes embedded commands.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            } else {
                VStack(spacing: 7) {
                    Image(systemName: "doc.text.magnifyingglass").font(.system(size: 30))
                    Text("No file preview").font(.headline)
                    Text("Choose a file and read its bounded local preview.").font(.caption)
                }.foregroundStyle(Color.readableSecondary).frame(maxWidth: .infinity, minHeight: 185)
            }
            if let issue { Text(issue).font(.caption).foregroundStyle(Color.warmAccent) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Append exact lines to draft") {
                    do {
                        guard let review, review.source.id == filename else { return }
                        let value = try review.append(to: draft, project: project, first: first, last: last)
                        guard accept(value) else { throw ProjectProblem("The project brief draft changed. Review again.") }
                        dismiss()
                    } catch { issue = error.localizedDescription }
                }.buttonStyle(ActionStyle(.primary)).disabled(review?.source.id != filename || excerpt == nil || model.resetting)
            }
        }.padding(22).frame(width: 620).background(WorkspaceBackground())
            .onChange(of: filename) { _ in review = nil; issue = nil }
    }
    private func load() {
        review = nil; issue = nil
        do {
            guard let project else { throw ProjectProblem("The project is no longer available.") }
            let value = try ProjectConventionsReview(project: project, path: filename)
            review = value; first = 1; last = min(value.lines.count, 12)
            while last > 1 && (try? value.excerpt(first: first, last: last)) == nil { last -= 1 }
        } catch { issue = error.localizedDescription }
    }
}
