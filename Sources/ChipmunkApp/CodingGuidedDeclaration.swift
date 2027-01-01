import Foundation
import CryptoKit

/// A recipe for re-reviewing a catalog-selected test declaration. Stores
/// only project-relative path, line/name/runner and an exact source digest;
/// never source content, executable argv, permission or approval.
struct CodingGuidedDeclaration: Codable, Hashable {
    let path: String
    let line: Int
    let name: String
    let runnerName: String
    let digest: Data

    init(selection: ProjectTestCatalog.Selected, catalog: ProjectTestCatalog) throws {
        let candidate = selection.candidate
        let duplicates = catalog.entries.filter { $0.runner == candidate.runner && $0.name == candidate.name }
        let samePath = duplicates.filter { $0.path.utf8.elementsEqual(candidate.path.utf8) }
        // The bounded catalog cannot establish global uniqueness, but refuse
        // ambiguity we can observe. Python/Swift/Rust aggregate invocation
        // paths do not always distinguish same names across reviewed files.
        let pathSpecific: Bool = [.nodeTest, .pytest, .go].contains(candidate.runner)
        guard catalog.entries.contains(where: { $0 == candidate && $0.path.utf8.elementsEqual(candidate.path.utf8) }),
              selection.file.id.utf8.elementsEqual(candidate.path.utf8),
              samePath.count == 1, pathSpecific || duplicates.count == 1,
              selection.command.reviewedCheckName == candidate.name,
              selection.command.reviewedCheckSource?.sameVersion(as: selection.file) == true else {
            throw ProjectProblem("This discovered declaration is ambiguous or changed. Choose a unique declaration, or explicitly use a manual named filter.")
        }
        path = candidate.path; line = candidate.line; name = candidate.name
        runnerName = candidate.runner.rawValue; digest = CodingSourceVersion(selection.file).digest
        guard valid else { throw ProjectProblem("The selected declaration could not be recorded.") }
    }

    // Preserve the historic source digest encoding used by durable receipts.
    // Exact path identity is independently required; Swift String equality
    // alone collapses canonically equivalent names from different entries.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.path.utf8.elementsEqual(rhs.path.utf8) && lhs.line == rhs.line && lhs.name == rhs.name &&
        lhs.runnerName == rhs.runnerName && lhs.digest == rhs.digest
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(Data(path.utf8)); hasher.combine(line); hasher.combine(name)
        hasher.combine(runnerName); hasher.combine(digest)
    }

    var runner: ProjectCheck? { ProjectCheck(rawValue: runnerName) }
    var valid: Bool {
        ProjectFolderScope.permitted(path) && line > 0 && digest.count == SHA256.byteCount &&
        runner?.supportsFilter == true && (1...128).contains(name.utf8.count) &&
        name.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }
    }

    var label: String { "\(path):\(line) · \(runnerName) / \(name)" }

    func source(in root: ProjectFolderScope, runner: ProjectCheck, filter: String) -> ProjectFile? {
        guard valid, self.runner == runner, name == filter, let file = try? root.read(path),
              file.id.utf8.elementsEqual(path.utf8), CodingSourceVersion(file).digest == digest else { return nil }
        let lines = file.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.indices.contains(line - 1), lines[line - 1].contains(name) else { return nil }
        return file
    }
}
