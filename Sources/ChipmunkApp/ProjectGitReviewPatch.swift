import Foundation

/// Shared exact-byte, display-only native review construction for committed
/// and working snapshots. Raw patch export remains a separate operation,
/// verified with git apply in a disposable base. Preserve the native byte
/// map across exact Git path/mode headers and across checked bundles.
enum ProjectGitReviewPatch {
    static func make(old: String, new: String, path: String, oldMode: String?, newMode: String?) throws -> (patch: ReviewPatch?, note: String?) {
        guard ProjectFolderScope.permitted(path), !path.contains(where: \.isNewline) else {
            return (nil, "This path cannot be represented without ambiguity in the line review. Use exact verified patch export instead.")
        }
        var meta = [String]()
        if oldMode == nil, let newMode { meta.append("new file mode " + newMode) }
        else if newMode == nil, let oldMode { meta.append("deleted file mode " + oldMode) }
        else if let oldMode, let newMode, oldMode != newMode { meta += ["old mode " + oldMode, "new mode " + newMode] }
        let header = ["diff --git a/\(path) b/\(path)"] + meta + ["--- \(oldMode == nil ? "/dev/null" : "a/" + path)", "+++ \(newMode == nil ? "/dev/null" : "b/" + path)"]
        if old.utf8.elementsEqual(new.utf8) {
            guard !meta.isEmpty else { return (nil, "Both selected sides contain identical bytes and mode.") }
            let display = header.joined(separator: "\n")
            let file = ReviewPatch.File(id: 0, path: path, text: display, additions: 0, deletions: 0)
            return (try ReviewPatch(generatedText: display, file: file), "File metadata only; no textual changes.")
        }

        // The native comparison now distinguishes CRLF, bare CR, Unicode
        // canonical spellings and escaped controls. Keep its exact map,
        // rather than reparsing its model-facing annotation text as Git.
        let preview = try ReviewPatch.compare(old, new, name: path)
        guard preview.files.count == 1, let native = preview.files.first else {
            throw ProjectProblem("The exact native text preview could not be assembled.")
        }
        let lines = native.text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > 3, lines[0].hasPrefix("diff --git "), lines[1].hasPrefix("--- "), lines[2].hasPrefix("+++ "),
              preview.text.utf8.starts(with: native.text.utf8) else {
            throw ProjectProblem("The exact native text preview could not be assembled.")
        }
        let display = (header + lines.dropFirst(3).map(String.init)).joined(separator: "\n")
        let offset = header.count - 3
        let exactLines = Dictionary(uniqueKeysWithValues: native.exactLines.map { ($0.key + offset, $0.value) })
        let annotationBytes = preview.text.utf8.dropFirst(native.text.utf8.count)
        guard let annotations = ProjectFolderScope.exactUTF8(annotationBytes) else {
            throw ProjectProblem("The exact native review annotations could not be preserved.")
        }
        let file = ReviewPatch.File(id: 0, path: path, text: display, additions: native.additions,
                                    deletions: native.deletions, exactLines: exactLines)
        return (try ReviewPatch(generatedText: display + annotations, file: file), nil)
    }

    /// Compose only already checked native reviews, preserving each exact
    /// path, byte map, and deterministic display order. Their explanatory
    /// model-facing annotation sections are not parsed as source lines.
    static func combine(_ patches: [ReviewPatch]) throws -> ReviewPatch {
        guard (1...ProjectGitChanges.maxBundleRows).contains(patches.count),
              patches.allSatisfy({ $0.files.count == 1 }) else {
            throw ProjectProblem("Choose a bounded set of exact native Git reviews.")
        }
        var files: [ReviewPatch.File] = [], total = 0, text = [String]()
        for patch in patches {
            guard let file = patch.files.first, ProjectFolderScope.permitted(file.path),
                  !files.contains(where: { $0.path.utf8.elementsEqual(file.path.utf8) }) else {
                throw ProjectProblem("The exact selected Git review labels are ambiguous.")
            }
            total += patch.text.utf8.count + (text.isEmpty ? 0 : 1)
            guard total <= ReviewPatch.maxBytes else { throw ReviewIssue.tooLarge }
            files.append(ReviewPatch.File(id: files.count, path: file.path, text: file.text,
                additions: file.additions, deletions: file.deletions, exactLines: file.exactLines))
            text.append(patch.text)
        }
        return try ReviewPatch(generatedText: text.joined(separator: "\n"), files: files)
    }
}
