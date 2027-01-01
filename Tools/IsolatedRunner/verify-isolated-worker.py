#!/usr/bin/env python3
"""Run the packaged application's documented synthetic isolated self-check."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess

p = argparse.ArgumentParser()
p.add_argument("app", type=Path)
args = p.parse_args()
app = args.app.absolute()
exe = app / "Contents/MacOS/Chipmunk"
manifest = app / "Contents/XPCServices/ChipmunkIsolatedPython.xpc/Contents/Resources/IsolatedRuntimeManifest.json"
if not exe.is_file() or not manifest.is_file():
    p.exit(1, "The package lacks a bundled isolated Python worker.\n")
digest = hashlib.sha256(manifest.read_bytes()).hexdigest()
try:
    run = subprocess.run([str(exe), "--temporary-library", "--verify-isolated-python"],
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=100)
except subprocess.TimeoutExpired:
    p.exit(1, "The isolated runner diagnostic did not finish; it was not retried.\n")
prefix = "CHIPMUNK_ISOLATED_DIAGNOSTIC:"
rows = [line[len(prefix):] for line in run.stdout.decode("utf-8", errors="replace").splitlines() if line.startswith(prefix)]
if run.returncode != 0 or len(rows) != 1:
    p.exit(1, "The packaged app returned no unique confirmed isolated-runner result.\n")
report = json.loads(rows[0])
expected = ["baseline", "repair", "sandbox", "mutation", "outputLimit", "cancellation", "asyncRefused", "identityRefused", "cleanup", "candidateWorkflow", "guidedWorkflow", "unappliedProposal", "unicodeFixture", "matrixWorkflow", "passed"]
if report.get("runtime") != "3.13.18" or report.get("runtimeDigest") != digest or any(report.get(key) is not True for key in expected):
    p.exit(1, "Isolated runner diagnostic failed: " + json.dumps(report, sort_keys=True) + "\n")
print("Actual packaged isolated Python worker:", report["runtime"], digest)
print("Exact baseline to repair, OS file/network restriction, fork prevention, mutation refusal, output cap, cancellation, async refusal, runtime identity, durable Code Subagent candidate qualification, Guided isolated receipt, failed and passed pre-write copies with untouched sources, exact Unicode fixture, independent matrix alternatives on one baseline and cleanup verified.")
