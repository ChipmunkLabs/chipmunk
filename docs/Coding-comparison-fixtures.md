# Reproducible coding repair comparison

Generate two identical, dependency-free synthetic Python workspaces in a
**new absolute directory outside Chipmunk**:

```sh
python3 Tools/coding-comparison-fixtures.py --output /tmp/chipmunk-comparison-001
```

Choose a fresh destination every time. The generator refuses existing paths
and does not contact a provider, run a model, or access credentials.
Three tasks cover interval normalization, revision selection, and exact
integer allocation. Each task has a deliberately faulty implementation,
a written specification, and visible standard-library tests.

Assign candidate-a and candidate-b to the two tools in either order. Give
them the same task instructions, model/route where possible, time/token
budget and initial files. Point each tool only at its candidate directory
or task folder. Never share the independent `grader/` directory before
they finish. Do not let either tool edit the visible tests or task prompts.
Run each visible suite from its task directory:

```sh
python3 -B -m unittest -v test_visible.py
```

Review proposed edits before running them. From the generated packet root,
score both candidates using the same independent evaluator:

```sh
python3 -B grader/score.py candidate-a
python3 -B grader/score.py candidate-b
```

The JSON report gives 5 independent check groups per task, 15 groups total,
including seeded cases and independent reference algorithms. Lower scores
produce exit status 1; 15/15 produces 0. Invalid paths, changed immutable
prompt/tests, failed imports or timeouts fail closed for the affected task.
Initial file hashes are included for reproducibility. The evaluator has a
bounded per-task timeout and uses only fixed Python commands and a minimal
environment. It does not launch model or vendor clients.

**This is not a security sandbox.** Python candidates execute with the
invoking account’s permissions. Use reviewed synthetic code and a disposable
account or proper OS sandbox if needed; don't provide private files or
credentials. An independent grader outside the workspace is a blinding
convention, not permission isolation or protection from deliberate score
tampering.

Record tool/model versions, visible tests, independent score, elapsed time,
human interventions, approvals, requests and actual cost where known.
Repeat with additional independently authored tasks and alternating order.
A 15/15 score on these small fixtures is useful evidence, not proof of
OpenCode parity or superior general-purpose coding performance.

## Opt-in actual Apple evaluations

On a Mac with Apple Intelligence available, run all three developer-only
fixtures together. They are disabled in the default test run. Keep the
complete log for each run, including failures.

```sh
log="$(mktemp -t chipmunk-apple-repair)"
CHIPMUNK_INTERVAL_LIVE=1 CHIPMUNK_MORE_BENCHMARKS_LIVE=1 \
  swift test --no-parallel --filter 'AppleIntervalBenchmarkTests|AppleAdditionalCodingBenchmarkTests' > "$log" 2>&1
python3 Tools/coding-benchmark-report.py --require-solved "$log"
```

Check both exit statuses and confirm the report contains exactly one each
of `01-intervals`, `02-events` and `03-allocation`. Swift checks the harness.
The report's `--require-solved` flag also fails on an unsolved receipt, but
it cannot detect a missing task by itself.

Each disposable project uses the Guided Apple Python repair request, parser,
on-device client and usage ledger. The harness supplies approvals only for
these synthetic projects. It runs the original three visible tests, checks
the proposed function against the existing Python syntax allowlist before
applying it and reruns the visible tests. If the syntax review declines
the first proposal, the harness discards it through Guided and approves
one alternative from the original snapshot. No rejected code is executed.
A failed visible check can inform another attempt. All attempts count
toward the three-request cap, including rejected proposals. An invalid
response envelope or unchanged proposal ends that trial. Only after the
last attempt does a separate directory supply five independent tests per
task. Their output never enters a repair request.

### Local development results, December 31, 2026

| Full run | Solved | Metered requests |
| --- | ---: | ---: |
| Earlier direct-client benchmark | 0/3 | 8 |
| Direct-client baseline repeated before the change | 0/3 | 9 |
| First Guided request and parser | 2/3 | 6 |
| Revised retry guidance | 3/3 | 6 |
| Repeated through the app usage ledger | 3/3 | 6 |
| After refining the integer-division prompt | 3/3 | 6 |
| After adding the discard option, original tasks in a six-task run | 3/3 | 6 |
| Final standalone run of the original three tasks | 3/3 | 6 |
| Final release integration check, before copy-only UI wording adjustments | 3/3 | 6 |

The visible and independent test digests matched across runs. These are
small, known development tasks. Prompts were refined using the written
requirements, source and visible failures. Keep failed runs in comparisons
and use new, unseen tasks to estimate performance on other projects.

Three supplemental local trials covered page counts, consecutive runs
and index pairs. On first exposure all three initial proposals failed
the existing syntax review. After developing the discard option, the same
three tasks scored 2/3 in six requests. The page-count and consecutive-run
alternatives passed visible and independent checks. Both index-pair
suggestions used prohibited loop forms and were never executed. The
six-task report therefore failed the strict all-solved check. These
supplemental trials are separate from the three fixtures above.
