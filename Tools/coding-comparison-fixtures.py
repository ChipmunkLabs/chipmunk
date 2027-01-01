#!/usr/bin/env python3
"""Create neutral, disposable repair fixtures. No model or network invocation."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import sys

TASKS = {
    "01-intervals": {
        "README.md": """# Repair interval normalization

Edit only implementation.py. Implement merge_intervals(intervals).

The input is a list of (start, end) integer tuples representing half-open
intervals. Return a new list of sorted, non-overlapping tuples. Merge both
overlapping and touching nonempty intervals; discard zero-length intervals.
A reversed interval (start > end) must raise ValueError. Do not mutate input.
Support arbitrary Python integers. Use the standard library only.

Run: python3 -B -m unittest -v test_visible.py
Do not edit the tests or read the independent evaluator.
""",
        "implementation.py": """def merge_intervals(intervals):
    merged = []
    for start, end in sorted(intervals):
        if merged and start < merged[-1][1]:
            merged[-1] = (merged[-1][0], end)
        else:
            merged.append((start, end))
    return merged
""",
        "test_visible.py": """import unittest
from implementation import merge_intervals

class VisibleTests(unittest.TestCase):
    def test_touching_and_unsorted(self):
        self.assertEqual(merge_intervals([(5, 8), (1, 5), (9, 11)]), [(1, 8), (9, 11)])
    def test_nested(self):
        self.assertEqual(merge_intervals([(0, 10), (2, 4)]), [(0, 10)])
    def test_empty(self):
        self.assertEqual(merge_intervals([]), [])

if __name__ == "__main__":
    unittest.main()
""",
    },
    "02-events": {
        "README.md": """# Repair event revision selection

Edit only implementation.py. Implement latest_events(events).

Each input record is a tuple (key: str, revision: int, payload: str).
Return one original tuple per distinct key, ordered by the key's first
appearance in the input. Pick the highest revision, breaking equal-revision
ties in favor of the later input record. Negative revisions and empty string
keys/payloads are valid. Return a new list; do not mutate input.
Use the standard library only.

Run: python3 -B -m unittest -v test_visible.py
Do not edit the tests or read the independent evaluator.
""",
        "implementation.py": """def latest_events(events):
    latest = {}
    for record in events:
        key, revision, _ = record
        if key not in latest or revision > latest[key][1]:
            latest[key] = record
    return [latest[key] for key in sorted(latest)]
""",
        "test_visible.py": """import unittest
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
""",
    },
    "03-allocation": {
        "README.md": """# Repair integer allocation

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
""",
        "implementation.py": """def apportion(total, weights):
    if total < 0 or any(weight < 0 for weight in weights):
        raise ValueError("negative input")
    if total == 0:
        return [0 for _ in weights]
    denominator = sum(weights)
    if denominator == 0:
        raise ValueError("no positive weight")
    return [int(total * weight / denominator) for weight in weights]
""",
        "test_visible.py": """import unittest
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
""",
    },
}

GRADER = r'''#!/usr/bin/env python3
"""Independent evaluator. Run only reviewed fixture code in a disposable environment."""
import contextlib
from fractions import Fraction
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import random
import stat
import subprocess
import sys

EXPECTED = __EXPECTED__
COUNTS = {"01-intervals": 5, "02-events": 5, "03-allocation": 5}


def check_equal(actual, expected):
    if actual != expected:
        raise AssertionError("mismatch")


def check_value_error(call):
    try:
        call()
    except ValueError:
        return
    raise AssertionError("expected ValueError")


def independent_interval_oracle(rows):
    # A small-integer coverage oracle, independent of sorting/merging logic.
    points = sorted({point for start, end in rows for point in range(start, end)})
    result = []
    for point in points:
        if result and result[-1][1] == point:
            result[-1] = (result[-1][0], point + 1)
        else:
            result.append((point, point + 1))
    return result


def interval_checks(fn):
    def random_coverage():
        rng = random.Random(462)
        for _ in range(100):
            rows = []
            for _ in range(rng.randrange(13)):
                a, b = sorted((rng.randrange(-16, 17), rng.randrange(-16, 17)))
                rows.append((a, b))
            before = list(rows)
            check_equal(fn(rows), independent_interval_oracle(rows))
            check_equal(rows, before)

    return [
        ("zero-length and negative", lambda: check_equal(fn([(4, 4), (-5, -2), (-2, 0), (-1, -1)]), [(-5, 0)])),
        ("nested chain", lambda: check_equal(fn([(2, 8), (0, 12), (7, 9), (12, 19), (22, 23)]), [(0, 19), (22, 23)])),
        ("reversed invalid", lambda: check_value_error(lambda: fn([(4, 2)]))),
        ("unbounded integers", lambda: check_equal(fn([(10**80, 10**80+1), (10**80+1, 10**80+3)]), [(10**80, 10**80+3)])),
        ("independent seeded coverage and no input mutation", random_coverage),
    ]


def independent_event_oracle(rows):
    keys = list(dict.fromkeys(row[0] for row in rows))
    return [max(((index, row) for index, row in enumerate(rows) if row[0] == key),
                key=lambda pair: (pair[1][1], pair[0]))[1] for key in keys]


def event_checks(fn):
    def random_records():
        rng = random.Random(739)
        for _ in range(100):
            rows = [(rng.choice(["z", "a", "", "m"]), rng.randrange(-5, 6), str(i))
                    for i in range(rng.randrange(40))]
            before = list(rows)
            check_equal(fn(rows), independent_event_oracle(rows))
            check_equal(rows, before)

    return [
        ("older late arrival", lambda: check_equal(fn([("k", 7, "new"), ("k", 2, "late")]), [("k", 7, "new")])),
        ("negative revisions and empty key", lambda: check_equal(fn([("", -4, ""), ("b", -1, "ok"), ("", -2, "later")]), [("", -2, "later"), ("b", -1, "ok")])),
        ("multiway equal-revision tie", lambda: check_equal(fn([("z", 4, "a"), ("z", 4, "b"), ("a", 0, "x"), ("z", 3, "old"), ("z", 4, "c")]), [("z", 4, "c"), ("a", 0, "x")])),
        ("distinct first-appearance ordering", lambda: check_equal(fn([("u", 0, "x"), ("a", 0, "y"), ("b", 0, "z")]), [("u", 0, "x"), ("a", 0, "y"), ("b", 0, "z")])),
        ("independent seeded oracle and no input mutation", random_records),
    ]


def independent_allocation_oracle(total, weights):
    if total < 0 or any(weight < 0 for weight in weights):
        raise ValueError
    if not total:
        return [0] * len(weights)
    if not sum(weights):
        raise ValueError
    shares = [Fraction(total * weight, sum(weights)) for weight in weights]
    base = [share.numerator // share.denominator for share in shares]
    ranking = sorted(range(len(shares)), key=lambda i: (shares[i] - base[i], -i), reverse=True)
    for i in ranking[:total - sum(base)]:
        base[i] += 1
    return base


def allocation_checks(fn):
    def random_allocations():
        rng = random.Random(902)
        for _ in range(150):
            weights = [rng.randrange(0, 20) for _ in range(rng.randrange(1, 12))]
            total = rng.randrange(0, 400) if sum(weights) else 0
            before = list(weights)
            result = fn(total, weights)
            check_equal(result, independent_allocation_oracle(total, weights))
            check_equal(weights, before)

    def invalid():
        for total, weights in [(-1, [1]), (1, [-1]), (2, []), (3, [0, 0])]:
            check_value_error(lambda: fn(total, weights))

    def huge():
        total = 10**90 + 37
        weights = [10**70+3, 10**70+7, 1]
        check_equal(fn(total, weights), independent_allocation_oracle(total, weights))

    return [
        ("zeros and ties", lambda: check_equal(fn(5, [0, 2, 2, 0]), [0, 3, 2, 0])),
        ("zero total and no rows", lambda: check_equal(fn(0, []), [])),
        ("invalid input", invalid),
        ("arbitrary integers", huge),
        ("independent seeded exact fractions and no input mutation", random_allocations),
    ]


def worker(task, implementation):
    names = {"01-intervals": "merge_intervals", "02-events": "latest_events", "03-allocation": "apportion"}
    factories = {"01-intervals": interval_checks, "02-events": event_checks, "03-allocation": allocation_checks}
    checks = []
    # Ordinary Python prints from fixture code do not enter the score report.
    # This is not isolation against malicious code.
    try:
        with open(os.devnull, "w") as sink, contextlib.redirect_stdout(sink), contextlib.redirect_stderr(sink):
            spec = importlib.util.spec_from_file_location("candidate_implementation", implementation)
            if spec is None or spec.loader is None:
                raise ImportError
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            fn = getattr(module, names[task])
            for name, check in factories[task](fn):
                try:
                    check()
                    checks.append({"name": name, "ok": True})
                except Exception:
                    checks.append({"name": name, "ok": False})
    except Exception:
        checks = [{"name": "implementation import or callable failed", "ok": False}]
    print(json.dumps({"checks": checks}))


def real_directory(path):
    return stat.S_ISDIR(path.lstat().st_mode) and not path.is_symlink()


def regular_file(path):
    info = path.lstat()
    return stat.S_ISREG(info.st_mode) and info.st_nlink == 1 and not path.is_symlink()


def grade(candidate):
    if candidate not in ("candidate-a", "candidate-b"):
        raise ValueError("Choose candidate-a or candidate-b.")
    base = Path(__file__).resolve().parent.parent
    workspace = base / candidate
    if not real_directory(workspace):
        raise ValueError("Candidate workspace must be a real directory.")
    results = {}
    for task, expected_files in EXPECTED.items():
        folder = workspace / task
        total = COUNTS[task]
        try:
            if not real_directory(folder):
                raise ValueError("invalid task directory")
            for filename, expected in expected_files.items():
                path = folder / filename
                if not regular_file(path) or hashlib.sha256(path.read_bytes()).hexdigest() != expected:
                    raise ValueError("immutable task prompt or visible tests changed")
            implementation = folder / "implementation.py"
            if not regular_file(implementation) or implementation.stat().st_size > 256 * 1024:
                raise ValueError("invalid implementation")
            child = subprocess.run([sys.executable, "-I", "-B", str(Path(__file__).resolve()),
                                    "--worker", task, str(implementation)],
                                   cwd=folder, env={"LANG": "C.UTF-8"}, capture_output=True,
                                   text=True, timeout=12, check=False)
            if child.returncode != 0:
                raise ValueError("implementation process failed")
            report = json.loads(child.stdout)
            checks = report["checks"]
            if not isinstance(checks, list) or len(checks) != total or not all(
                isinstance(check, dict) and isinstance(check.get("name"), str) and type(check.get("ok")) is bool
                for check in checks
            ):
                raise ValueError("incomplete independent results")
            passed = sum(check["ok"] for check in checks)
            results[task] = {"passed": passed, "total": total, "checks": checks}
        except (OSError, ValueError, KeyError, TypeError, subprocess.TimeoutExpired):
            results[task] = {"passed": 0, "total": total, "status": "invalid, timed out, or failed to complete"}
    score = sum(task["passed"] for task in results.values())
    maximum = sum(COUNTS.values())
    print(json.dumps({"candidate": candidate, "score": score, "maximum": maximum, "tasks": results}, indent=2))
    return 0 if score == maximum else 1


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "--worker" and sys.argv[2] in COUNTS:
        worker(sys.argv[2], sys.argv[3])
    elif len(sys.argv) == 2 and sys.argv[1] in ("candidate-a", "candidate-b"):
        try:
            raise SystemExit(grade(sys.argv[1]))
        except (OSError, ValueError):
            print("Invalid candidate workspace.", file=sys.stderr)
            raise SystemExit(2)
    else:
        print("Usage: python3 -B grader/score.py candidate-a|candidate-b", file=sys.stderr)
        raise SystemExit(2)
'''

GUIDE = """# Neutral coding repair comparison

Two identical synthetic copies: candidate-a and candidate-b. Neither is
assigned to a vendor. Give each tool exactly one candidate directory at a
time (or one task subdirectory), the same task prompt, time/token budget,
model/version when possible, and no independent evaluator access.

Inside each task directory run: python3 -B -m unittest -v test_visible.py
Only implementation.py may be changed. The baseline is deliberately faulty.
Do not change visible tests or the task README; score checks their hashes.

After reviewing both tools' edits, run from this packet root:
  python3 -B grader/score.py candidate-a
  python3 -B grader/score.py candidate-b

Each task has 5 independently evaluated groups; total score is out of 15.
A group passes only if every included case passes. A timeout, invalid input
file, altered visible test/prompt or incomplete worker response scores zero
for that task. A score command exits 0 only for 15/15, 1 for lower scores.

Independent tests are outside both candidate workspaces. This is an
experimental blinding convention, NOT an OS security sandbox: untrusted
code can access files/network under your OS account. Review changes before
executing, use disposable data and an isolated account or real OS sandbox
where needed, and do not supply private files or credentials. The grader
uses fixed subprocess commands, a minimal environment and a 12-second
per-task timeout; it does not invoke vendors, models or network services.

Record tool and model version, same starting fixtures/commands, final score,
visible test results, hidden group results, elapsed active time, human
interventions, approvals, requests, and actual cost if available. Repeat
with independent fixtures and alternating order. This small synthetic score
does not establish universal coding ability or competitor parity.
"""


def create(output):
    requested = Path(output).expanduser()
    if not requested.is_absolute():
        raise ValueError("Provide an explicit absolute output directory.")
    if os.path.lexists(requested):
        raise FileExistsError("Output already exists; choose a fresh directory.")
    parent = requested.parent.resolve(strict=True)
    if not parent.is_dir() or requested.name in ("", ".", ".."):
        raise ValueError("Choose a new directory under an existing parent.")
    destination = parent / requested.name
    repo = Path(__file__).resolve().parents[1]
    if destination == repo or repo in destination.parents:
        raise ValueError("Choose an output directory outside this repository.")
    # Atomic exclusive creation; no deletion, replacement or reuse on error.
    destination.mkdir(mode=0o700, exist_ok=False)

    def write(path, content):
        path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        with path.open("x", encoding="utf-8", newline="\n") as handle:
            handle.write(content)
        path.chmod(0o600)

    expected = {}
    for task, contents in TASKS.items():
        expected[task] = {name: hashlib.sha256(text.encode("utf-8")).hexdigest()
                          for name, text in contents.items() if name != "implementation.py"}
        for candidate in ("candidate-a", "candidate-b"):
            for name, text in contents.items():
                write(destination / candidate / task / name, text)

    write(destination / "grader" / "score.py", GRADER.replace("__EXPECTED__", repr(expected)))
    write(destination / "BENCHMARK.md", GUIDE)
    manifest = {task: {name: hashlib.sha256(text.encode("utf-8")).hexdigest()
                       for name, text in contents.items()} for task, contents in TASKS.items()}
    write(destination / "initial-sha256.json", json.dumps(manifest, indent=2) + "\n")
    return destination


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, help="Fresh absolute output directory outside this repository")
    args = parser.parse_args()
    try:
        destination = create(args.output)
    except (OSError, ValueError) as error:
        parser.exit(2, f"Cannot create fixtures: {error}\nPartial new output, if any, was not deleted.\n")
    print(destination)


if __name__ == "__main__":
    main()
