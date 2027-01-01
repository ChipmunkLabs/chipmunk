import Foundation
import Testing

private struct AdditionalRepairSpec {
    let id: String
    let function: String
    let parameters: String
    let specification: String
    let original: String
    let visible: String
    let independent: String
    var independentTestCount = 5
    static let events = AdditionalRepairSpec(
        id: "02-events", function: "latest_events", parameters: "events",
        specification: #"""
# Repair event revision selection

Edit only implementation.py. Implement latest_events(events).

Each input record is a tuple (key: str, revision: int, payload: str).
Return one original tuple per distinct key, ordered by the key's first
appearance in the input. Pick the highest revision, breaking equal-revision
ties in favor of the later input record. Negative revisions and empty string
keys/payloads are valid. Return a new list; do not mutate input.
Use the standard library only.

Run: python3 -B -m unittest -v test_visible.py
Do not edit the tests or read the independent evaluator.
"""# + "\n",
        original: #"""
def latest_events(events):
    latest = {}
    for record in events:
        key, revision, _ = record
        if key not in latest or revision > latest[key][1]:
            latest[key] = record
    return [latest[key] for key in sorted(latest)]
"""# + "\n",
        visible: #"""
import unittest
from implementation import latest_events

class VisibleTests(unittest.TestCase):
    def test_first_seen_order(self):
        self.assertEqual(latest_events([("z", 1, "a"), ("a", 2, "b"), ("z", 3, "c")]),
                         [("z", 3, "c"), ("a", 2, "b")])
    def test_equal_revision_uses_later(self):
        self.assertEqual(latest_events([("x", 2, "old"), ("x", 2, "new")]), [("x", 2, "new")])
    def test_empty(self):
        self.assertEqual(latest_events([]), [])

if __name__ == "__main__":
    unittest.main()
"""# + "\n",
        independent: #"""
import importlib.util, random, sys, unittest
spec = importlib.util.spec_from_file_location("candidate", sys.argv[1])
candidate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(candidate)
fn = candidate.latest_events
def oracle(rows):
    keys = list(dict.fromkeys(row[0] for row in rows))
    return [max(((idx, row) for idx, row in enumerate(rows) if row[0] == key),
                 key=lambda pair: (pair[1][1], pair[0]))[1] for key in keys]
class Independent(unittest.TestCase):
    def test_older_late(self):
        self.assertEqual(fn([("k",7,"new"),("k",2,"late")]),[("k",7,"new")])
    def test_negative_empty(self):
        self.assertEqual(fn([("",-4,""),("b",-1,"ok"),("",-2,"later")]),[("",-2,"later"),("b",-1,"ok")])
    def test_multiway_tie(self):
        self.assertEqual(fn([("z",4,"a"),("z",4,"b"),("a",0,"x"),("z",3,"old"),("z",4,"c")]),[("z",4,"c"),("a",0,"x")])
    def test_order(self):
        self.assertEqual(fn([("u",0,"x"),("a",0,"y"),("b",0,"z")]),[("u",0,"x"),("a",0,"y"),("b",0,"z")])
    def test_seeded_no_mutation(self):
        rng=random.Random(739)
        for _ in range(100):
            rows=[(rng.choice(["z","a","","m"]),rng.randrange(-5,6),str(i)) for i in range(rng.randrange(40))]
            before=list(rows)
            self.assertEqual(fn(rows),oracle(rows))
            self.assertEqual(rows,before)
unittest.main(argv=[sys.argv[0]],verbosity=2)
"""# + "\n")

    static let allocation = AdditionalRepairSpec(
        id: "03-allocation", function: "apportion", parameters: "total,weights",
        specification: #"""
# Repair integer allocation

Edit only implementation.py. Implement apportion(total, weights).

total and weights are Python integers; all must be nonnegative (otherwise
raise ValueError). Distribute total units proportionally by the largest
remainder method: floor each exact proportional share, then distribute
remaining units to the largest fractional remainders, breaking ties by
lowest input index. A zero total returns a list of zeros matching weights
(including [] when no weights). Positive total with no positive weight
raises ValueError. Do not mutate weights; support arbitrary-size integers.
Use the standard library only.

Run: python3 -B -m unittest -v test_visible.py
Do not edit the tests or read the independent evaluator.
"""# + "\n",
        original: #"""
def apportion(total, weights):
    if total < 0 or any(weight < 0 for weight in weights):
        raise ValueError("negative input")
    if total == 0:
        return [0 for _ in weights]
    denominator = sum(weights)
    if denominator == 0:
        raise ValueError("no positive weight")
    return [int(total * weight / denominator) for weight in weights]
"""# + "\n",
        visible: #"""
import unittest
from implementation import apportion

class VisibleTests(unittest.TestCase):
    def test_tied_remainders(self):
        self.assertEqual(apportion(2, [1, 1, 1]), [1, 1, 0])
    def test_total_and_proportions(self):
        self.assertEqual(apportion(11, [2, 3, 5]), [2, 3, 6])
    def test_zero_total(self):
        self.assertEqual(apportion(0, [0, 0]), [0, 0])

if __name__ == "__main__":
    unittest.main()
"""# + "\n",
        independent: #"""
import importlib.util, random, sys, unittest
from fractions import Fraction
spec=importlib.util.spec_from_file_location("candidate",sys.argv[1])
candidate=importlib.util.module_from_spec(spec)
spec.loader.exec_module(candidate)
fn=candidate.apportion
def oracle(total,weights):
    if total<0 or any(w<0 for w in weights):
        raise ValueError
    if not total:
        return [0]*len(weights)
    if not sum(weights):
        raise ValueError
    shares=[Fraction(total*w,sum(weights)) for w in weights]
    base=[s.numerator//s.denominator for s in shares]
    ranking=sorted(range(len(shares)),key=lambda i:(shares[i]-base[i],-i),reverse=True)
    for i in ranking[:total-sum(base)]:
        base[i]+=1
    return base
class Independent(unittest.TestCase):
    def test_zero_weight_ties(self):
        self.assertEqual(fn(5,[0,2,2,0]),[0,3,2,0])
    def test_empty_zero(self):
        self.assertEqual(fn(0,[]),[])
    def test_invalid(self):
        for total,weights in [(-1,[1]),(1,[-1]),(2,[]),(3,[0,0])]:
            with self.assertRaises(ValueError):
                fn(total,weights)
    def test_huge(self):
        total=10**90+37
        weights=[10**70+3,10**70+7,1]
        self.assertEqual(fn(total,weights),oracle(total,weights))
    def test_seeded_exact_no_mutation(self):
        rng=random.Random(902)
        for _ in range(150):
            weights=[rng.randrange(0,20) for _ in range(rng.randrange(1,12))]
            total=rng.randrange(0,400) if sum(weights) else 0
            before=list(weights)
            self.assertEqual(fn(total,weights),oracle(total,weights))
            self.assertEqual(weights,before)
unittest.main(argv=[sys.argv[0]],verbosity=2)
"""# + "\n")
}

/// Actual local model quality trials, not automatic source writes. Each runs
/// one neutral synthetic task, reviewed AST-constrained proposed functions,
/// fixed bounded checks, and an independent unseen grader exactly once.
/// Normal check processes are trusted-only; no hostile-code sandbox claim.
@MainActor
struct AppleAdditionalCodingBenchmarkTests {
    private let review = #"""
import ast, sys
def decline(reason):
    print("Review gate decline:",reason)
    raise SystemExit(2)
try:
    tree=ast.parse(sys.argv[1])
except SyntaxError:
    decline("invalid Python syntax")
if len(tree.body)!=1 or not isinstance(tree.body[0],ast.FunctionDef):
    decline("expected exactly one top-level function")
fn=tree.body[0]
if fn.name!=sys.argv[2] or fn.decorator_list or fn.returns or fn.type_comment:
    decline("wrong function or decorator/annotation")
def check_args(args,expected=None):
    if args.posonlyargs or args.kwonlyargs or args.vararg or args.kwarg or args.defaults:
        decline("signature/default/variadic argument")
    if any(a.annotation for a in args.args):
        decline("annotated arguments")
    names=[a.arg for a in args.args]
    if expected is not None and names!=expected:
        decline("expected exact parameter names")
    if any(n.startswith("__") for n in names):
        decline("reserved argument")
check_args(fn.args,sys.argv[3].split(","))
allowed=set("""Module FunctionDef arguments arg Lambda Return Assign For If Raise Expr Call keyword
Name Load Store Constant Tuple List Dict Set Subscript Slice Compare Lt LtE Eq Gt GtE NotEq Is IsNot In NotIn
BoolOp And Or UnaryOp USub UAdd Not BinOp Add Sub Mult FloorDiv Mod AugAssign Continue Break Attribute
ListComp GeneratorExp DictComp SetComp comprehension IfExp Pass""".split())
calls={"sorted","reversed","max","min","len","list","tuple","dict","set","ValueError","enumerate","range","zip","sum","abs","divmod","any","all","int"}
methods={"append","sort","extend","pop","values","keys","items","get","setdefault","count","index"}
nodes=list(ast.walk(tree))
if len(nodes)>650 or sum(isinstance(n,ast.FunctionDef) for n in nodes)!=1:
    decline("oversized or nested function")
def allowed_attribute(node):
    return isinstance(node.value,ast.Name) and (node.attr in methods or (node.value.id=="dict" and node.attr=="fromkeys"))
for node in nodes:
    if type(node).__name__ not in allowed:
        decline("unsupported node "+type(node).__name__)
    if isinstance(node,ast.Name) and node.id.startswith("__"):
        decline("reserved name")
    if isinstance(node,ast.Lambda):
        check_args(node.args)
        if not 1<=len(node.args.args)<=2:
            decline("unsupported lambda signature")
    if isinstance(node,ast.Attribute) and not allowed_attribute(node):
        decline("unsupported attribute")
    if isinstance(node,ast.Call):
        target=node.func
        if isinstance(target,ast.Name) and target.id in calls:
            name=target.id
        elif isinstance(target,ast.Attribute) and allowed_attribute(target):
            name=target.attr
        else:
            decline("unsupported call")
        if name=="range":
            # The synthetic task includes enormous integer totals. Accept
            # iteration over known short input/container lengths, not an
            # arbitrary model-derived integer or per-unit expansion.
            if len(node.args)!=1:
                decline("range must use one bounded length")
            length=node.args[0]
            safe_small=isinstance(length,ast.Constant) and type(length.value) is int and 0<=length.value<=1000
            safe_len=isinstance(length,ast.Call) and isinstance(length.func,ast.Name) and length.func.id=="len" and len(length.args)==1 and isinstance(length.args[0],ast.Name) and not length.keywords
            if not (safe_small or safe_len):
                decline("range over arbitrary integer refused")
        for kw in node.keywords:
            if name not in {"sorted","sort","max","min"}:
                decline("unsupported keyword")
            if kw.arg=="key" and isinstance(kw.value,ast.Lambda):
                continue
            if kw.arg=="reverse" and name in {"sorted","sort"} and isinstance(kw.value,ast.Constant) and type(kw.value.value) is bool:
                continue
            decline("unsupported keyword value")
    if isinstance(node,ast.Constant):
        value=node.value
        if type(value) not in (str,int,bool,type(None)):
            decline("unsupported constant")
        if isinstance(value,str) and len(value)>200:
            decline("oversize string")
        if type(value) is int and abs(value)>10**12:
            decline("oversize integer")
print("Reviewed pure-function syntax")
"""#

    private func run(_ task: AdditionalRepairSpec) async throws {
        let goal = """
            \(task.specification)

            Return only one complete unannotated function \(task.function)(\(task.parameters)).
            Use plain Python loops, comprehensions, lists/dicts and simple pure built-ins.
            Sorting lambdas and exact integer //, %, divmod are permitted. No true division,
            import, file/network/reflective access, nested functions, or while loops.
            Iterate input-sized containers; range must be range(len(container)) or a small constant, never range(total).
            """
        try await AppleGuidedRepairBenchmark(id: task.id, goal: goal, original: task.original,
            visible: task.visible, independent: task.independent, review: review,
            reviewArguments: [task.function, task.parameters], independentTestCount: task.independentTestCount).run()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_MORE_BENCHMARKS_LIVE"] == "1"))
    func actualAppleLatestEvents() async throws { try await run(.events) }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_MORE_BENCHMARKS_LIVE"] == "1"))
    func actualAppleExactAllocation() async throws { try await run(.allocation) }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_APPLE_AUDIT"] == "1"))
    func actualApplePages() async throws { try await run(.pages) }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_APPLE_AUDIT"] == "1"))
    func actualAppleRuns() async throws { try await run(.runs) }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_APPLE_AUDIT"] == "1"))
    func actualApplePairs() async throws { try await run(.pairs) }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_APPLE_TRANSFER"] == "1"))
    func actualAppleRounding() async throws { try await run(.rounding) }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_APPLE_TRANSFER"] == "1"))
    func actualAppleKeepLast() async throws { try await run(.distinct) }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_APPLE_TRANSFER"] == "1"))
    func actualAppleReserve() async throws { try await run(.reserve) }
}

// Previously exercised development cases. Preserve the exact requirements,
// protected tests and separate graders when comparing prompt changes.
private extension AdditionalRepairSpec {
    static let pages = AdditionalRepairSpec(
        id: "04-pages", function: "page_count", parameters: "records,capacity",
        specification: #"""
Edit only implementation.py. Implement page_count(records,capacity).

Return the number of pages necessary to hold all records with at most capacity records per page. Both arguments are integers of arbitrary size. Empty input needs zero pages. Raise ValueError for any negative record count or nonpositive capacity, even with no records. Preserve exact integer arithmetic.
"""#, original: #"""
def page_count(records, capacity):
    if records < 0 or capacity < 0:
        raise ValueError("invalid size")
    return records // capacity
"""# + "\n", visible: #"""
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
"""# + "\n", independent: #"""
import unittest, sys, importlib.util, itertools
spec=importlib.util.spec_from_file_location("candidate",sys.argv.pop())
candidate=importlib.util.module_from_spec(spec)
spec.loader.exec_module(candidate)
fn=candidate.page_count
class IndependentTests(unittest.TestCase):
    def test_empty(self):
        self.assertEqual(fn(0,1),0)
    def test_unusable(self):
        for pair in [(0,0),(-1,5),(0,-1),(4,-8),(-1,-1)]:
            with self.assertRaises(ValueError): fn(*pair)
    def test_large(self):
        d=10**90
        self.assertEqual(fn(d*d+1,d),d+1)
    def test_small(self):
        for n in range(101):
            for d in range(1,28):
                q,r=divmod(n,d)
                answer=fn(n,d)
                self.assertIs(type(answer),int)
                self.assertEqual(answer,q+int(r!=0))
    def test_unit(self):
        self.assertEqual(fn(10**60,1),10**60)

unittest.main()
"""# + "\n")

    static let runs = AdditionalRepairSpec(
        id: "05-runs", function: "pack_runs", parameters: "values",
        specification: #"""
Edit only implementation.py. Implement pack_runs(values).

Given a list of integers, return a fresh list of (value, count) tuples for consecutive runs of equal values, in order. Keep separate runs of the same value separate. Do not modify the input. Handle empty lists and negative values.
"""#, original: #"""
def pack_runs(values):
    counts = {}
    for value in values:
        counts[value] = counts.get(value, 0) + 1
    return list(counts.items())
"""# + "\n", visible: #"""
import unittest
from implementation import pack_runs

class VisibleTests(unittest.TestCase):
    def test_separated(self):
        self.assertEqual(pack_runs([2,2,3,2]), [(2,2),(3,1),(2,1)])
    def test_single(self):
        self.assertEqual(pack_runs([4]), [(4,1)])
    def test_empty(self):
        self.assertEqual(pack_runs([]), [])
"""# + "\n", independent: #"""
import unittest, sys, importlib.util, itertools
spec=importlib.util.spec_from_file_location("candidate",sys.argv.pop())
candidate=importlib.util.module_from_spec(spec)
spec.loader.exec_module(candidate)
fn=candidate.pack_runs
class IndependentTests(unittest.TestCase):
    def test_alternating(self):
        self.assertEqual(fn([2,3,2,3]),[(2,1),(3,1),(2,1),(3,1)])
    def test_zero(self):
        self.assertEqual(fn([0,0,-1,-1,0]),[(0,2),(-1,2),(0,1)])
    def test_long(self):
        self.assertEqual(fn([3]*200+[1]*50),[(3,200),(1,50)])
    def test_fresh(self):
        row=[]
        self.assertIsNot(fn(row),row)
    def test_small(self):
        for size in range(7):
            for data in itertools.product([-1,0,2], repeat=size):
                row=list(data)
                expected=[(k,len(list(g))) for k,g in itertools.groupby(data)]
                self.assertEqual(fn(row),expected)
                self.assertEqual(row,list(data))

unittest.main()
"""# + "\n")

    static let pairs = AdditionalRepairSpec(
        id: "06-pairs", function: "find_pair", parameters: "values,target",
        specification: #"""
Edit only implementation.py. Implement find_pair(values,target).

Return a tuple (i, j) of distinct indices with i < j for which values[i] + values[j] equals target. Among all matches, choose the smallest j, then the smallest i. Return None if no pair exists. Values are integers, possibly negative or repeated. Do not mutate the input list.
"""#, original: #"""
def find_pair(values, target):
    seen = {}
    for j, value in enumerate(values):
        seen[value] = j
        if target - value in seen:
            return (seen[target - value], j)
    return None
"""# + "\n", visible: #"""
import unittest
from implementation import find_pair

class VisibleTests(unittest.TestCase):
    def test_duplicates(self):
        self.assertEqual(find_pair([3,3], 6), (0,1))
    def test_earliest(self):
        self.assertEqual(find_pair([2,2,7], 9), (0,2))
    def test_absent(self):
        self.assertIsNone(find_pair([0,5,8], 2))
"""# + "\n", independent: #"""
import unittest, sys, importlib.util, itertools
spec=importlib.util.spec_from_file_location("candidate",sys.argv.pop())
candidate=importlib.util.module_from_spec(spec)
spec.loader.exec_module(candidate)
fn=candidate.find_pair
class IndependentTests(unittest.TestCase):
    def test_empty(self):
        self.assertIsNone(fn([],0))
    def test_no_reuse(self):
        self.assertIsNone(fn([-4],-8))
    def test_precedence(self):
        self.assertEqual(fn([2,7,3,8],10),(1,2))
    def test_huge(self):
        self.assertEqual(fn([10**90,1,-10**90],0),(0,2))
    def test_small(self):
        for n in range(6):
            for data in itertools.product([-2,0,1],repeat=n):
                for t in range(-4,3):
                    row=list(data)
                    answer=next(((i,j) for j in range(n) for i in range(j) if data[i]+data[j]==t),None)
                    self.assertEqual(fn(row,t),answer)
                    self.assertEqual(row,list(data))

unittest.main()
"""# + "\n")
}

// Transfer set fixed after the development prompt iterations. Keep the first
// measured run in the evidence package even when a task is not solved.
private extension AdditionalRepairSpec {
    static let rounding = AdditionalRepairSpec(
        id: "07-rounding", function: "round_ratio", parameters: "number,scale",
        specification: #"""
Edit only implementation.py. Implement round_ratio(number,scale).

Round the exact fraction number / scale to the nearest integer. Round a tie away
from zero, for both signs. Inputs are integers of arbitrary size. Reject a zero
or negative scale with ValueError. Return an integer without using floats.
"""#, original: #"""
def round_ratio(number, scale):
    if scale < 0:
        raise ValueError("invalid scale")
    return number // scale
"""# + "\n", visible: #"""
import unittest
from implementation import round_ratio

class VisibleTests(unittest.TestCase):
    def test_tie(self):
        self.assertEqual(round_ratio(5, 2), 3)
    def test_negative(self):
        self.assertEqual(round_ratio(-7, 3), -2)
    def test_invalid(self):
        with self.assertRaises(ValueError):
            round_ratio(1, 0)
"""# + "\n", independent: #"""
import importlib.util, sys, unittest
from fractions import Fraction
spec = importlib.util.spec_from_file_location("candidate", sys.argv[1])
candidate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(candidate)
fn = candidate.round_ratio

class Independent(unittest.TestCase):
    def test_grid(self):
        for n in list(range(-65, 66)) + [10**82 + 9, -10**89 - 27]:
            for scale in list(range(1, 24)) + [10**81, 2 * abs(n) + 1]:
                value = Fraction(n, scale)
                expected = int(value + Fraction(1 if n >= 0 else -1, 2))
                observed = fn(n, scale)
                self.assertIs(type(observed), int)
                self.assertEqual(observed, expected)
    def test_invalid(self):
        for scale in (0, -1, -10**50):
            with self.assertRaises(ValueError):
                fn(0, scale)
unittest.main(argv=[sys.argv[0]], verbosity=2)
"""# + "\n", independentTestCount: 2)

    static let distinct = AdditionalRepairSpec(
        id: "08-last", function: "keep_last", parameters: "items",
        specification: #"""
Edit only implementation.py. Implement keep_last(items).

For a list of integers, remove all but the final occurrence of each value.
Preserve the order of the surviving positions from left to right. Return a
new list, including for empty input. Never change the input.
"""#, original: #"""
def keep_last(items):
    result = []
    for value in items:
        if value not in result:
            result.append(value)
    return result
"""# + "\n", visible: #"""
import unittest
from implementation import keep_last

class VisibleTests(unittest.TestCase):
    def test_repeat(self):
        self.assertEqual(keep_last([1, 2, 1, 3]), [2, 1, 3])
    def test_already_distinct(self):
        self.assertEqual(keep_last([8, 2]), [8, 2])
    def test_empty(self):
        self.assertEqual(keep_last([]), [])
"""# + "\n", independent: #"""
import importlib.util, itertools, sys, unittest
spec = importlib.util.spec_from_file_location("candidate", sys.argv[1])
candidate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(candidate)
fn = candidate.keep_last

class Independent(unittest.TestCase):
    def test_small_lists(self):
        for length in range(7):
            for seq in itertools.product((-9, 0, 4), repeat=length):
                data = list(seq)
                expected = [item for i, item in enumerate(seq) if item not in seq[i+1:]]
                result = fn(data)
                self.assertEqual(result, expected)
                self.assertEqual(data, list(seq))
                self.assertIsNot(result, data)
    def test_many_values(self):
        seq = list(range(200)) + [1, -1, 19, 2, 0, 2]
        self.assertEqual(fn(seq), list(dict.fromkeys(reversed(seq)))[::-1])
unittest.main(argv=[sys.argv[0]], verbosity=2)
"""# + "\n", independentTestCount: 2)

    static let reserve = AdditionalRepairSpec(
        id: "09-reserve", function: "minimum_reserve", parameters: "deltas",
        specification: #"""
Edit only implementation.py. Implement minimum_reserve(deltas).

Given a list of signed integer changes, find the smallest nonnegative initial
balance that never becomes negative after any step, applying the changes in the
order given. A balance of zero is allowed at any point. Return zero for the
empty list. Do not mutate the input. Support arbitrarily large integers.
"""#, original: #"""
def minimum_reserve(deltas):
    balance = 0
    for delta in deltas:
        balance += delta
    return max(0, -balance)
"""# + "\n", visible: #"""
import unittest
from implementation import minimum_reserve

class VisibleTests(unittest.TestCase):
    def test_early_low(self):
        self.assertEqual(minimum_reserve([-4, 7, -2]), 4)
    def test_positive(self):
        self.assertEqual(minimum_reserve([5, -3]), 0)
    def test_empty(self):
        self.assertEqual(minimum_reserve([]), 0)
"""# + "\n", independent: #"""
import importlib.util, itertools, sys, unittest
spec = importlib.util.spec_from_file_location("candidate", sys.argv[1])
candidate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(candidate)
fn = candidate.minimum_reserve

class Independent(unittest.TestCase):
    def test_minimal_feasible(self):
        for length in range(7):
            for seq in itertools.product((-3, 0, 2), repeat=length):
                data = list(seq)
                result = fn(data)
                self.assertIs(type(result), int)
                self.assertEqual(data, list(seq))
                self.assertEqual(min([result] + [result + sum(seq[:k+1]) for k in range(length)]), 0)
    def test_large(self):
        self.assertEqual(fn([10**61, -10**70, -7, 10**82]), 10**70 + 7 - 10**61)
unittest.main(argv=[sys.argv[0]], verbosity=2)
"""# + "\n", independentTestCount: 2)
}
