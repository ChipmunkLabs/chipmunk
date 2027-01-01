import Foundation

/// Local in-memory working-copy authority. It identifies only the exact
/// file originally opened for this draft; it is not an apply approval.
struct ProjectEditorLease {
    let id = UUID()
    let root: ProjectFolderScope
    let session: String?
    let file: ProjectFile

    init(file: ProjectFile, root: ProjectFolderScope, session: String?) throws {
        guard try root.read(file.id).sameVersion(as: file) else {
            throw ProjectProblem("The selected source changed. Refresh before opening a working copy.")
        }
        self.file = file; self.root = root; self.session = session
    }

    func matches(file: ProjectFile, root: ProjectFolderScope, session: String?) -> Bool {
        self.root == root && self.session == session && self.file.sameVersion(as: file)
    }

    func validate(file: ProjectFile, root: ProjectFolderScope, session: String?) throws {
        guard matches(file: file, root: root, session: session),
              try root.read(self.file.id).sameVersion(as: self.file) else {
            throw ProjectProblem("This working copy belongs to an older source, project or conversation. Copy it or reopen the exact source.")
        }
    }

    /// ProjectEdit preserves uniformly CRLF input. Compare the actual
    /// normalized replacement from the same edit constructor, not Swift's
    /// canonically equivalent String equality or an informal draft label.
    func validateDraft(_ edit: ProjectEdit, draft: String) throws {
        let expected = try ProjectEdit(file: file, replacement: draft)
        guard expected.replacement.utf8.elementsEqual(edit.replacement.utf8) else {
            throw ProjectProblem("The requested replacement is not the exact current working copy. Preview it again.")
        }
    }
}
