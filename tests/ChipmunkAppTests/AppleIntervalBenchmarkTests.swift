import Foundation
import Testing

/// Opt-in actual local model benchmark of the synthetic interval repair.
/// Only a small reviewed pure-Python function is permitted to execute.
/// This validity gate is not an OS sandbox or a general Python safety proof.
@MainActor
struct AppleIntervalBenchmarkTests {
    private let original = """
    def merge_intervals(intervals):
        merged = []
        for start, end in sorted(intervals):
            if merged and start < merged[-1][1]:
                merged[-1] = (merged[-1][0], end)
            else:
                merged.append((start, end))
        return merged

    """

    private let visible = """
    import unittest
    from implementation import merge_intervals
    class Visible(unittest.TestCase):
        def test_touching_and_unsorted(self):
            self.assertEqual(merge_intervals([(5,8),(1,5),(9,11)]), [(1,8),(9,11)])
        def test_nested(self):
            self.assertEqual(merge_intervals([(0,10),(2,4)]), [(0,10)])
        def test_empty(self):
            self.assertEqual(merge_intervals([]), [])

    """

    // Kept outside the selected project. Only the visible runner output
    // enters repair requests; hidden results are evaluated once at the end.
    private let independent = #"""
    import importlib.util, random, sys, unittest
    spec = importlib.util.spec_from_file_location("candidate", sys.argv[1])
    candidate = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(candidate)
    fn = candidate.merge_intervals
    class Independent(unittest.TestCase):
        def test_zero_negative(self):
            self.assertEqual(fn([(4,4),(-5,-2),(-2,0),(-1,-1)]), [(-5,0)])
        def test_nested_chain(self):
            self.assertEqual(fn([(2,8),(0,12),(7,9),(12,19),(22,23)]), [(0,19),(22,23)])
        def test_reversed(self):
            with self.assertRaises(ValueError):
                fn([(4,2)])
        def test_large_integer(self):
            self.assertEqual(fn([(10**80,10**80+1),(10**80+1,10**80+3)]), [(10**80,10**80+3)])
        def test_independent_seeded_coverage(self):
            rng = random.Random(462)
            for _ in range(60):
                rows = [tuple(sorted((rng.randrange(-16,17),rng.randrange(-16,17)))) for _ in range(rng.randrange(13))]
                before = list(rows)
                points = sorted({p for a,b in rows for p in range(a,b)})
                expected = []
                for point in points:
                    if expected and expected[-1][1] == point:
                        expected[-1] = (expected[-1][0],point+1)
                    else:
                        expected.append((point,point+1))
                self.assertEqual(fn(rows),expected)
                self.assertEqual(rows,before)
    unittest.main(argv=[sys.argv[0]], verbosity=2)
    """#

    // Parse only; no imports, top-level execution, reflective access, file
    // access, arbitrary calls, decorators, while loops or nested functions.
    // The opt-in fixture is disposable, and ProjectProcess also bounds
    // execution; this intentionally accepts only simple implementation forms.
    private let review = #"""
    import ast, sys
    def decline(reason):
        print("Review gate decline:", reason)
        raise SystemExit(2)
    text = sys.argv[1]
    try:
        tree = ast.parse(text)
    except SyntaxError as error:
        decline("SyntaxError at line %s, column %s" % (error.lineno, error.offset))
    if len(tree.body) != 1 or not isinstance(tree.body[0], ast.FunctionDef):
        decline("expected exactly one top-level function")
    fn = tree.body[0]
    args = fn.args
    if fn.name != "merge_intervals":
        decline("unexpected function name")
    if fn.decorator_list or fn.returns or fn.type_comment:
        decline("decorator, return annotation or type comment")
    if args.posonlyargs or args.kwonlyargs or args.vararg or args.kwarg or args.defaults:
        decline("unsupported signature/default/variadic argument")
    if len(args.args) != 1 or args.args[0].arg != "intervals" or args.args[0].annotation:
        decline("expected one unannotated intervals parameter")
    allowed = set("""Module FunctionDef arguments arg Return Assign AnnAssign For If Raise Expr Call
    Name Load Store Constant Tuple List Subscript Slice Compare Lt LtE Eq Gt GtE NotEq Is IsNot
    BoolOp And Or UnaryOp USub UAdd Not BinOp Add Sub AugAssign Continue Break Attribute
    ListComp GeneratorExp comprehension IfExp Pass""".split())
    calls = {"sorted","max","min","len","list","tuple","ValueError"}
    methods = {"append","sort","extend","pop"}
    nodes = list(ast.walk(tree))
    if len(nodes) > 400 or sum(isinstance(n, ast.FunctionDef) for n in nodes) != 1:
        decline("too many syntax nodes or nested function")
    for node in nodes:
        if type(node).__name__ not in allowed:
            decline("unsupported syntax node " + type(node).__name__)
        if isinstance(node, ast.Name) and node.id.startswith("__"):
            decline("reserved name")
        if isinstance(node, ast.Attribute) and (node.attr not in methods or not isinstance(node.value, ast.Name)):
            decline("unsupported attribute " + node.attr[:80])
        if isinstance(node, ast.Call):
            target = node.func
            if not ((isinstance(target, ast.Name) and target.id in calls)
                    or (isinstance(target, ast.Attribute) and target.attr in methods)):
                decline("unsupported call target " + type(target).__name__ + " " + getattr(target, "id", "")[:80])
            if node.keywords:
                decline("keyword arguments not permitted")
        if isinstance(node, ast.AnnAssign):
            # Annotations can resolve arbitrary names at runtime.
            decline("annotated assignment not permitted")
        if isinstance(node, ast.Constant):
            value = node.value
            if type(value) not in (str,int,bool,type(None)):
                decline("unsupported constant type")
            if isinstance(value,str) and len(value) > 200:
                decline("oversize string constant")
            if type(value) is int and abs(value) > 10**12:
                decline("oversize integer constant")
    print("Reviewed pure-function syntax")
    """#

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_INTERVAL_LIVE"] == "1"))
    func appleIntervalRepairBenchmark() async throws {
        let goal = """
            Repair only merge_intervals(intervals). Inputs are a list of integer tuples representing half-open intervals.
            Return a new sorted list of non-overlapping tuples. Merge touching and overlapping intervals,
            discard zero-length intervals, raise ValueError for reversed intervals, support arbitrary integers,
            and never mutate the input. Use simple loops, lists, sorted, min/max and ValueError only;
            no imports, external I/O, nested functions, arbitrary calls or other code.
            """
        try await AppleGuidedRepairBenchmark(id: "01-intervals", goal: goal, original: original, visible: visible,
            independent: independent, review: review, reviewArguments: []).run()
    }
}
