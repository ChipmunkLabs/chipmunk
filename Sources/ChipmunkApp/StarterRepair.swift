import Foundation

/// Only a project just created from the reviewed template gets the shortcut.
/// This is a proposal for an ordinary Guided setup. No answers, model
/// selections, approvals, commands or execution receipts live in the preset.
enum StarterRepair: String, CaseIterable, Identifiable, Sendable {
    case bounds, pages
    var id: Self { self }
    var title: String { self == .bounds ? "Limit a value" : "Count pages" }
    var symbol: String { self == .bounds ? "slider.horizontal.3" : "doc.on.doc" }
    var example: String {
        self == .bounds ? "Clamp 20 to the range 0–10. The result should be 10." :
            "Fit 11 records on pages of 5. The last record needs a third page."
    }
    var source: String { self == .bounds ? "math_demo.py" : "implementation.py" }
    var tests: String { self == .bounds ? "test_math_demo.py" : "test_visible.py" }
    var filter: String { String(tests.dropLast(3)) }

    var goal: String {
        switch self {
        case .bounds:
            return """
            Edit only math_demo.py. Fix clamp(value, low, high) for integer inputs where low <= high.
            Return low below the range, high above the range and the unchanged value inside it.
            Keep the same function signature. Use only simple Python built-ins and no imports.
            """
        case .pages:
            return """
            Edit only implementation.py. Implement page_count(records,capacity).

            Return the number of pages necessary to hold all records with at most capacity records per page. Both arguments are integers of arbitrary size. Empty input needs zero pages. Raise ValueError for any negative record count or nonpositive capacity, even with no records. Preserve exact integer arithmetic.

            Return only one complete unannotated function page_count(records,capacity).
            Use plain Python loops, comprehensions, lists/dicts and simple pure built-ins.
            Sorting lambdas and exact integer //, %, divmod are permitted. No true division,
            import, file/network/reflective access, nested functions, or while loops.
            Iterate input-sized containers; range must be range(len(container)) or a small constant, never range(total).
            """
        }
    }

    var files: [StarterCodingProject.File] {
        switch self {
        case .bounds: return StarterCodingProject.files
        case .pages: return [
            .init(id: source, text: """
                def page_count(records, capacity):
                    if records < 0 or capacity < 0:
                        raise ValueError("invalid size")
                    return records // capacity

                """),
            .init(id: tests, text: """
                import unittest
                from implementation import page_count

                class VisibleTests(unittest.TestCase):
                    def test_partial(self):
                        self.assertEqual(page_count(11, 5), 3)
                    def test_exact(self):
                        self.assertEqual(page_count(15, 5), 3)
                    def test_invalid(self):
                        with self.assertRaises(ValueError):
                            page_count(2, 0)

                """),
            .init(id: "README.md", text: """
                # Count pages

                Fit 11 records on pages of 5. The result should be 3.
                Handle zero records, partial and full pages, and arbitrarily
                large integers. Reject negative counts and nonpositive
                capacities with ValueError. Avoid iterating over every record.

                Choose Review guided repair or set up Guided manually.
                Edit implementation.py and protect test_visible.py.
                Review the Python named check test_visible. It runs
                three examples. A compatible local Python runner is required.

                Checks run local project code with your permissions. Only
                approve trusted code. Inspect the baseline, edit manually or
                review a model suggestion, then inspect the diff. After the
                write, approve a new run and compare the results.

                """)
        ]
        }
    }

    /// Match bytes as well as names. A copied filename alone conveys no
    /// trust. The workflow separately revalidates Git eligibility and exact
    /// source versions before and during each approved action.
    func validate(_ draft: CodingWorkflowDraft, in index: ProjectIndex) throws {
        let inputs = draft.selection.files + draft.protectedSources.files
        guard draft.selection.root == index.root, !index.sourceScopeBlocked,
              draft.mode == .repair, draft.suite.primary.spec.runner == .python,
              draft.suite.primary.spec.filter.utf8.elementsEqual(filter.utf8),
              draft.suite.primary.spec.declaration == nil, draft.suite.additional.isEmpty,
              draft.selection.question.utf8.elementsEqual(goal.utf8),
              draft.selection.files.map(\.id) == [source], draft.protectedSources.files.map(\.id) == [tests],
              Set(index.entries.map { Data($0.id.utf8) }) == Set(files.map { Data($0.id.utf8) }),
              index.entries.allSatisfy({ !$0.missing }),
              inputs.allSatisfy({ item in files.contains {
                  $0.id.utf8.elementsEqual(item.id.utf8) && $0.text.utf8.elementsEqual(item.text.utf8)
              } }) else {
            throw ProjectProblem("This project has changed since creation. Check its files and select a fresh setup in Guided.")
        }
        try draft.validateSources()
    }
}
