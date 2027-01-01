#!/usr/bin/env python3
"""Summarize actual local model outcomes separately from infrastructure."""
import argparse
import json
import math
import re
import uuid
from pathlib import Path

# SHA-256 of each fixed visible test file followed by its independent grader.
# A matching digest identifies the fixtures. It cannot attest a run.
FIXTURES = {
    "01-intervals": "3d0cec02c8108719ef582b19d9111c57792884eadb59e78604f2f6a90b9b043f",
    "02-events": "1d60ecdcba7253c65f672e4bda48ac3d48941c07fe896914487b319c99c55497",
    "03-allocation": "9a1443d7760bd77c3c66d4f8a7fb08a3160a32452cfd443201ac457337774498",
    "04-pages": "f807a3a5e728e074717d6b73a2a198447709a410fe93d413c739fd07ced5da36",
    "05-runs": "454e84e29ab91ce3ddd8491ac9516585143937f4daf71b57362eafe34e5cb04f",
    "06-pairs": "48af80d9cc3c617dd97cf94f1f8b5ba0559e2ba2344dbf00769e8adc591a2977",
    "07-rounding": "425c2c0b99b82eaac004e6cedd8d2209623dd8c389bedbec91ad61c249f98abc",
    "08-last": "7d200255a1e794e7a2469cc404fee6dc43f2214442c866f56bdd3aa96bd7291d",
    "09-reserve": "35198c1f2ca220d46deb8122c07e2085dff800299996466ad64175c56597e01d"
}
SUITES = {
    "original": list(FIXTURES)[:3],
    "development": list(FIXTURES)[:6],
    "transfer": list(FIXTURES)[6:],
    "all": list(FIXTURES),
}

parser=argparse.ArgumentParser()
parser.add_argument("log",type=Path,nargs="+")
parser.add_argument("--require-solved",action="store_true")
parser.add_argument("--suite", choices=SUITES, help="Require one Apple receipt per expected task and exact protected fixture digests.")
args=parser.parse_args()
rows=[]
seen=set()
prefix="CHIPMUNK_BENCHMARK_RESULT:"
bool_fields=("infrastructurePassed","solved","visiblePassed","independentPassed","protectedUnchanged")
count_fields=("attemptedRounds","meteredAttempts","returnedResults","terminalReceipts","reviewedEdits",
              "timeoutDeclines","outputDeclines","reportedInputTokens","reportedOutputTokens",
              "unknownInputRequests","unknownOutputRequests")
def validate(row):
    if not isinstance(row,dict) or row.get("schema")!=2 or row.get("kind")!="actual-local-model":
        raise ValueError("Unrecognized benchmark schema or non-model outcome.")
    identity=str(uuid.UUID(row["evaluationID"]))
    if identity in seen:
        raise ValueError("Duplicate evaluation receipt across supplied logs.")
    if any(type(row.get(key)) is not bool for key in bool_fields):
        raise ValueError("Invalid outcome flag.")
    if any(type(row.get(key)) is not int or row[key]<0 for key in count_fields):
        raise ValueError("Invalid benchmark counts.")
    if any(not isinstance(row.get(key),str) or not row[key] for key in ("product","model","task")):
        raise ValueError("Missing benchmark identity.")
    if any(not re.fullmatch("[a-f0-9]{64}",row.get(key,"")) for key in ("protectedSHA256","finalImplementationSHA256")):
        raise ValueError("Invalid protected/result digest.")
    elapsed=row.get("elapsedSeconds")
    if type(elapsed) not in (int,float) or not math.isfinite(elapsed) or elapsed<0:
        raise ValueError("Invalid elapsed time.")
    if not (row["returnedResults"]<=row["meteredAttempts"]<=row["attemptedRounds"] and
            row["terminalReceipts"]<=row["meteredAttempts"] and row["reviewedEdits"]<=row["returnedResults"] and
            row["unknownInputRequests"]<=row["terminalReceipts"] and row["unknownOutputRequests"]<=row["terminalReceipts"] and
            row["returnedResults"]+row["timeoutDeclines"]+row["outputDeclines"]<=row["attemptedRounds"]):
        raise ValueError("Inconsistent benchmark counts.")
    if row["infrastructurePassed"] and (not row["protectedUnchanged"] or row["terminalReceipts"]!=row["meteredAttempts"]):
        raise ValueError("Inconsistent infrastructure result.")
    if row["solved"] and not all([row["infrastructurePassed"],row["visiblePassed"],row["independentPassed"],
            row["protectedUnchanged"],row["reviewedEdits"]>0,row["returnedResults"]>0]):
        raise ValueError("Inconsistent claimed solved result.")
    seen.add(identity)

for path in args.log:
    for line in path.read_text(encoding="utf-8",errors="replace").splitlines():
        if line.startswith(prefix):
            try:
                row=json.loads(line[len(prefix):])
                validate(row)
            except (ValueError,TypeError,KeyError) as exc:
                raise SystemExit(str(exc)) from exc
            rows.append(row)
if not rows:
    raise SystemExit("No machine-readable actual model results; no score established.")
if args.suite:
    expected = SUITES[args.suite]
    if sorted(row["task"] for row in rows) != sorted(expected):
        raise SystemExit("Expected each task exactly once: " + ", ".join(expected))
    for row in rows:
        if row["model"] != "Apple on-device" or row["product"] != "Chipmunk":
            raise SystemExit("Unexpected product or model for the specified suite.")
        if row["protectedSHA256"] != FIXTURES[row["task"]]:
            raise SystemExit("Protected fixture digest mismatch for " + row["task"])
        if not 1 <= row["attemptedRounds"] <= 3:
            raise SystemExit("Unexpected round count for " + row["task"])
    rows.sort(key=lambda row: row["task"])
summary={"evaluated":len(rows),"infrastructurePassed":sum(r["infrastructurePassed"] for r in rows),
         "solved":sum(r["solved"] for r in rows),"meteredAttempts":sum(r["meteredAttempts"] for r in rows),
         "returnedResults":sum(r["returnedResults"] for r in rows),"results":rows,
         "note":"Metered attempts are actual local route reservations, not guaranteed provider computation. Synthetic actual-model outcomes only; no comparative-superiority claim."}
print(json.dumps(summary,indent=2))
if summary["infrastructurePassed"] != len(rows): raise SystemExit(2)
if args.require_solved and summary["solved"] != len(rows): raise SystemExit(1)
