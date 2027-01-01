import Foundation
import Darwin

/// A tiny, intentionally buggy offline fixture. No credentials, dependency
/// downloads, Git initialization, shell command or inference. The owner must
/// choose the parent and approve the exact fresh folder and file bytes.
struct StarterCodingProject: Sendable {
    struct File: Identifiable, Equatable, Sendable {
        let id: String
        let text: String
    }
    static let files = [
        File(id: "math_demo.py", text: """
            def clamp(value, low, high):
                # Practice bug: values above high are not capped.
                return max(low, value)

            """),
        File(id: "test_math_demo.py", text: """
            import unittest
            from math_demo import clamp

            class ClampTests(unittest.TestCase):
                def test_below(self):
                    self.assertEqual(clamp(-2, 0, 10), 0)

                def test_inside(self):
                    self.assertEqual(clamp(4, 0, 10), 4)

                def test_above(self):
                    self.assertEqual(clamp(20, 0, 10), 10)

            if __name__ == "__main__":
                unittest.main()

            """),
        File(id: "README.md", text: """
            # Chipmunk coding practice

            This tiny Python example has one intentional bug and no external
            dependencies. Open math_demo.py to inspect the clamp function.
            Choose Review guided repair to check all three cases, or
            discover individual tests in Code. Protect test_math_demo.py.
            Approve a check only if you trust this fixture.
            A compatible local Python runner is required.

            The expected result for clamp(20, 0, 10) is 10. Repair the source
            using a reviewed edit, then rerun the named test. The other two
            tests should still pass. You can use Code with no model connected;
            a local or explicitly chosen model is needed for model suggestions.

            No test runs, model requests, package downloads, or Git changes
            occur just by creating this practice folder.

            """)
    ]
    let repair: StarterRepair
    let parent: ProjectFolderScope
    let name: String
    let expires: Date
    let nonce: UUID
    var destination: URL { parent.url.appendingPathComponent(name, isDirectory: true) }

    init(parent url: URL, repair: StarterRepair = .bounds, nonce: UUID = UUID(), now: Date = Date()) throws {
        self.repair = repair
        let parent = try ProjectFolderScope(url)
        guard try parent.url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true else {
            throw ProjectProblem("Choose a writable local folder for the practice project.")
        }
        let name = "Chipmunk Coding Demo-" + String(nonce.uuidString.prefix(8)).lowercased()
        guard parent.missing(name) else { throw ProjectProblem("This practice folder already exists. Choose a fresh destination.") }
        self.parent = parent; self.name = name; self.nonce = nonce
        expires = now.addingTimeInterval(300)
    }

    /// The exact reviewed folder is created exclusively, never overwritten.
    /// Any uncertain write is reported with its visible destination rather
    /// than recursively removing a potentially changed user folder.
    func create(now: Date = .now) throws -> ProjectFolderScope {
        guard now < expires else { throw ProjectProblem("The practice-folder preview expired. Review it again.") }
        let fd = try parent.openRoot()
        defer { close(fd) }
        guard mkdirat(fd, name, 0o700) == 0 else {
            throw ProjectProblem("No practice folder was created. The destination may exist or be unwritable.")
        }
        do {
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                throw ProjectProblem("The new folder changed before verification.")
            }
            let sub = try ProjectFolderScope(destination)
            let child = try sub.openRoot()
            defer { close(child) }
            var opened = stat()
            guard fstat(child, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino else {
                throw ProjectProblem("The new folder identity changed.")
            }
            for item in repair.files {
                let plan = try ProjectNewFilePlan(root: sub, session: nil, source: nonce, path: item.id, text: item.text, now: now)
                switch plan.apply(now: now) {
                case .created(let verified):
                    guard verified.text.utf8.elementsEqual(item.text.utf8) else { throw ProjectProblem("A practice source did not read back exactly.") }
                case .notCreated(let reason), .needsInspection(let reason): throw ProjectProblem(reason)
                }
            }
            // Directory fsync failure is not represented as success.
            guard fsync(child) == 0, fsync(fd) == 0, (try? ProjectFolderScope(destination)) == sub else {
                throw ProjectProblem("The practice folder could not be durably verified.")
            }
            for item in repair.files {
                let file = try sub.read(item.id)
                guard file.text.utf8.elementsEqual(item.text.utf8) else { throw ProjectProblem("Practice file changed before final verification.") }
            }
            return sub
        } catch {
            throw ProjectProblem("Creation started but the folder was not fully verified. Inspect the new folder before retrying: \(destination.path). \(error.localizedDescription)")
        }
    }
}
