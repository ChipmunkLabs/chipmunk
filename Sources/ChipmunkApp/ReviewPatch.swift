import Foundation

struct ReviewIssue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }

    static let tooLarge = ReviewIssue("This diff is over 1 MiB. Paste a smaller patch to review it.")
}

/// Read-only presentation of a Git or unified diff. Paths are display labels,
/// never paths to open on disk. Keep the original text for the model.
struct ReviewPatch {
    struct File: Identifiable {
        let id: Int
        let path: String
        let text: String
        let additions: Int
        let deletions: Int
        /// Only in native in-memory comparisons; never inferred from pasted/Git patch text.
        var exactLines: [Int: ExactReviewLine] = [:]
    }
    struct ExactReviewLine: Equatable {
        let bytes: Data
        let detail: String
    }

    /// Native edit previews have a byte-exact map in addition to a readable
    /// display diff. Model-facing text includes explicitly labelled metadata.
    init(generatedText: String, file: File) throws {
        try self.init(generatedText: generatedText, files: [file])
    }

    /// Compose approved native file comparisons without reparsing away
    /// their exact byte maps. Raw pasted patches still use the parser below.
    init(generatedText: String, files: [File]) throws {
        guard generatedText.utf8.count <= Self.maxBytes else { throw ReviewIssue.tooLarge }
        guard (1...1_000).contains(files.count), Set(files.map(\.id)).count == files.count else {
            throw ReviewIssue("Inspect a generated comparison with unique, bounded file labels.")
        }
        text = generatedText
        self.files = files
    }

    static let maxBytes = 1 << 20
    static let reviewLimit = 96_000
    let id = UUID()
    let text: String
    let files: [File]

    init(_ input: String) throws {
        guard input.utf8.count <= Self.maxBytes else { throw ReviewIssue.tooLarge }
        guard !input.contains("\0") else { throw ReviewIssue("Paste a text diff without binary data.") }
        let lines = input.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.count <= 60_000 else { throw ReviewIssue("Inspect a patch with at most 60,000 lines.") }
        let git = lines.contains { $0.hasPrefix("diff --git ") }
        var starts = lines.indices.filter { i in
            if git { return lines[i].hasPrefix("diff --git ") }
            return lines[i].hasPrefix("--- ") && i + 1 < lines.count && lines[i + 1].hasPrefix("+++ ")
                && i + 2 < lines.count && lines[i + 2].hasPrefix("@@ ")
        }
        guard !starts.isEmpty else {
            throw ReviewIssue("Paste a unified diff starting with diff --git or the --- and +++ file headers.")
        }
        guard starts.count <= 1_000 else { throw ReviewIssue("Paste a patch with at most 1,000 files.") }
        starts.append(lines.endIndex)
        var files: [File] = []
        for i in 0..<(starts.count - 1) {
            let section = lines[starts[i]..<starts[i + 1]]
            var added = 0, deleted = 0, inHunk = false
            var oldName: String?, newName: String?
            var metadataChange = false
            for line in section {
                if line.hasPrefix("@@ ") { inHunk = true }
                else if inHunk {
                    if line.hasPrefix("+") { added += 1 }
                    if line.hasPrefix("-") { deleted += 1 }
                } else if line.hasPrefix("+++ ") || line.hasPrefix("--- ") {
                    let raw = line.dropFirst(4).prefix(while: { $0 != "\t" })
                    guard !raw.isEmpty, raw != "/dev/null" else { continue }
                    let name = String(raw.hasPrefix("a/") || raw.hasPrefix("b/") ? raw.dropFirst(2) : raw)
                    if line.hasPrefix("+++") { newName = name } else { oldName = name }
                } else if line.hasPrefix("rename to ") || line.hasPrefix("copy to ") {
                    newName = String(line.dropFirst(line.hasPrefix("copy") ? 8 : 10))
                    metadataChange = true
                } else if ["new mode ", "new file mode ", "deleted file mode ", "Binary files ", "GIT binary patch"]
                    .contains(where: { line.hasPrefix($0) }) {
                    metadataChange = true
                }
            }
            guard added + deleted > 0 || metadataChange else {
                throw ReviewIssue("Couldn’t find changed lines or file metadata in patch \(i + 1). Check the diff.")
            }
            let fallback = section.first?.components(separatedBy: " b/").last ?? "File \(i + 1)"
            files.append(File(id: i, path: newName ?? oldName ?? fallback,
                              text: section.joined(separator: "\n"), additions: added, deletions: deleted))
        }
        text = input
        self.files = files
    }
}
