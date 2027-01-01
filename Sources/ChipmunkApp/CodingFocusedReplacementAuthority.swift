import Foundation

extension CodingFocusedSourceContext {
    /// A scoped local text editor presents just the selected excerpt, even
    /// when the actual reviewed file is much larger. If a prior proposal was
    /// made for other bounds, do not hide it by silently resetting anything.
    func editableExcerpt(file: ProjectFile, replacement: String) -> String? {
        guard let segment = segments.first(where: { $0.file.sameVersion(as: file) }) else { return nil }
        let original = Data(file.text.utf8), revised = Data(replacement.utf8)
        let suffixCount = original.count - segment.range.upperBound
        guard revised.count >= segment.range.lowerBound + suffixCount,
              revised.prefix(segment.range.lowerBound).elementsEqual(original.prefix(segment.range.lowerBound)),
              revised.suffix(suffixCount).elementsEqual(original.suffix(suffixCount)) else { return nil }
        let exact = revised.subdata(in: segment.range.lowerBound..<(revised.count - suffixCount))
        guard let text = ProjectFolderScope.text(exact), text.utf8.elementsEqual(exact) else { return nil }
        return text
    }

    func replacingExcerpt(file: ProjectFile, with text: String) throws -> String {
        guard let segment = segments.first(where: { $0.file.sameVersion(as: file) }),
              text.utf8.count <= CodingTargetedEdits.maxSnippetBytes * 2 else {
            throw ProjectProblem("Keep the local excerpt edit within its exact reviewed range and size limit.")
        }
        let original = Data(file.text.utf8)
        var updated = original
        updated.replaceSubrange(segment.range, with: Data(text.utf8))
        guard let replacement = ProjectFolderScope.text(updated), replacement.utf8.elementsEqual(updated) else { throw ProjectProblem("The focused local source replacement is outside the safe UTF-8 file limit.") }
        return replacement
    }

    /// Local full-file reconstruction may be far larger than the disclosed
    /// excerpt. Prove both unchanged exterior segments by exact bytes (not
    /// equivalent Strings), and prove omitted files are fully unchanged.
    func validateReplacements(_ replacements: [String: String], files: [ProjectFile]) throws {
        guard matches(files: files), CodingSourceEligibility.samePaths(Set(replacements.keys), Set(files.map(\.id))),
              replacements.values.reduce(0, { $0 + $1.utf8.count }) <= CodingWorkflowSelection.maxLocalBytes else {
            throw ProjectProblem("Keep reconstructed local files within the exact reviewed manifest and 256 KB total.")
        }
        for (i, file) in files.enumerated() {
            guard let replacement = replacements[file.id], let exact = ProjectFolderScope.text(Data(replacement.utf8)), exact.utf8.elementsEqual(replacement.utf8) else {
                throw ProjectProblem("The reconstructed source is not safe bounded UTF-8 text.")
            }
            let original = Data(file.text.utf8), revised = Data(replacement.utf8)
            if let range = allowedRanges[i + 1] {
                let suffixCount = original.count - range.upperBound
                guard revised.count >= range.lowerBound + suffixCount,
                      revised.prefix(range.lowerBound).elementsEqual(original.prefix(range.lowerBound)),
                      revised.suffix(suffixCount).elementsEqual(original.suffix(suffixCount)) else {
                    throw ProjectProblem("The replacement changes undisclosed bytes outside the reviewed source range: " + file.id)
                }
                let middleCount = revised.count - range.lowerBound - suffixCount
                guard middleCount <= CodingTargetedEdits.maxSnippetBytes * 2 else {
                    throw ProjectProblem("The replacement expands the selected excerpt beyond a bounded targeted edit.")
                }
            } else if revised != original {
                throw ProjectProblem("An omitted source must remain entirely byte-identical: " + file.id)
            }
        }
    }
}
