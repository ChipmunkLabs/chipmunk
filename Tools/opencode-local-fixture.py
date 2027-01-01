#!/usr/bin/env python3
"""Optional, deterministic OpenCode 2.x local workflow comparison on macOS.

This is not an intelligence benchmark. It drives the installed CLI against
a scripted throwaway loopback completion endpoint with a synthetic project.
No paid provider, saved credentials, user workspace, updates or downloads.
The runner fails closed if the local-only fixture sandbox cannot be used.
"""
import argparse
import hashlib
import http.server
import json
import os
import pathlib
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time

SOURCE = (
    "def clamp(value, low, high):\n"
    "    # Practice bug: values above high are not capped.\n"
    "    return max(low, value)\n"
)
FIXED = SOURCE.replace("return max(low, value)", "return min(high, max(low, value))")
TESTS = """import unittest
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
"""


def bounded_process(argv, cwd, env, seconds=40):
    process = subprocess.Popen(argv, cwd=cwd, env=env, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, start_new_session=True)
    try:
        output, errors = process.communicate(timeout=seconds)
        return process.returncode, output, errors, False
    except subprocess.TimeoutExpired:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        output, errors = process.communicate()
        return process.returncode, output, errors, True


def scenario(binary, attempt_denied=False):
    with tempfile.TemporaryDirectory(prefix="chipmunk-opencode-fixture-", dir="/private/tmp") as temporary:
        base = pathlib.Path(temporary).resolve()
        for name in ("home", "config", "data", "cache", "tmp", "work"):
            (base / name).mkdir(mode=0o700)
        work = base / "work"
        source, tests = work / "math_demo.py", work / "test_math_demo.py"
        source.write_text(SOURCE, encoding="utf-8")
        tests.write_text(TESTS, encoding="utf-8")
        original_tests = hashlib.sha256(tests.read_bytes()).digest()
        requests = []

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.0"

            def log_message(self, *_args):
                pass

            def do_GET(self):
                if self.path != "/v1/models":
                    self.send_error(404)
                    return
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(b'{"data":[{"id":"synthetic","object":"model"}]}')

            def do_POST(self):
                try:
                    size = int(self.headers.get("Content-Length", "0"))
                    if self.path != "/v1/chat/completions" or not 0 < size <= 1_000_000 or len(requests) >= 8:
                        self.send_error(400)
                        return
                    body = json.loads(self.rfile.read(size))
                    if body.get("model") != "synthetic":
                        self.send_error(400)
                        return
                except (ValueError, TypeError, AttributeError):
                    self.send_error(400)
                    return
                tools = {t.get("function", {}).get("name") for t in body.get("tools", [])}
                count = sum(m.get("role") == "tool" for m in body.get("messages", []))
                requests.append(len(tools))
                action, args = None, None
                if tools and count == 0 and "read" in tools:
                    action, args = "read", {"path": str(source)}
                elif tools and count == 1 and "edit" in tools:
                    action = "edit"
                    if attempt_denied:
                        args = {"path": str(tests), "oldString": "self.assertEqual(clamp(20, 0, 10), 10)",
                                "newString": "self.assertTrue(True)"}
                    else:
                        args = {"path": str(source), "oldString": "    return max(low, value)",
                                "newString": "    return min(high, max(low, value))"}
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.end_headers()

                def emit(delta, finish=None, usage=None):
                    chunk = {"id": "synthetic-call", "object": "chat.completion.chunk",
                             "created": int(time.time()), "model": "synthetic",
                             "choices": [{"index": 0, "delta": delta, "finish_reason": finish}]}
                    if usage:
                        chunk["usage"] = usage
                    self.wfile.write(("data: " + json.dumps(chunk) + "\n\n").encode())

                try:
                    if action:
                        emit({"role": "assistant", "tool_calls": [{"index": 0, "id": "fixture-" + action,
                              "type": "function", "function": {"name": action, "arguments": json.dumps(args)}}]})
                        reason = "tool_calls"
                    else:
                        emit({"role": "assistant", "content": "Synthetic fixture response. Tests are graded separately."})
                        reason = "stop"
                    emit({}, reason, {"prompt_tokens": 20, "completion_tokens": 5, "total_tokens": 25})
                    self.wfile.write(b"data: [DONE]\n\n")
                except (BrokenPipeError, ConnectionResetError):
                    pass

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        config = {
            "update": "disable", "model": "fixture/synthetic",
            "providers": {"fixture": {"name": "Disposable fixture", "env": ["FIXTURE_API_KEY"],
                "package": "@opencode/ai/providers/openai-compatible",
                "settings": {"baseURL": f"http://127.0.0.1:{server.server_port}/v1", "timeout": 10000},
                "models": {"synthetic": {"name": "Scripted fixture", "limit": {"context": 32000, "output": 2000}}}}},
            "policies": [{"action": "provider.use", "resource": "*", "effect": "deny"},
                         {"action": "provider.use", "resource": "fixture", "effect": "allow"}],
            "permissions": [{"action": "*", "resource": "*", "effect": "deny"}] + [
                {"action": action, "resource": path, "effect": "allow"}
                for action in ("read", "edit") for path in (str(source), "math_demo.py")
            ],
            "formatter": False, "snapshots": False,
        }
        config_dir = base / "config" / "opencode"
        config_dir.mkdir(mode=0o700)
        (config_dir / "opencode.json").write_text(json.dumps(config), encoding="utf-8")
        env = {"HOME": str(base / "home"), "XDG_CONFIG_HOME": str(base / "config"),
               "XDG_DATA_HOME": str(base / "data"), "XDG_CACHE_HOME": str(base / "cache"),
               "TMPDIR": str(base / "tmp"), "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
               "LANG": "en_US.UTF-8", "FIXTURE_API_KEY": "synthetic-only",
               "OPENCODE_DISABLE_AUTOUPDATE": "1", "OPENCODE_DISABLE_MODELS_FETCH": "1",
               "OPENCODE_DISABLE_DEFAULT_PLUGINS": "1"}
        # A test-only macOS sandbox, not an app runtime security guarantee.
        # Permit writes only to the fresh temporary directory and /dev/null;
        # allow only loopback networking and prevent reads of personal home
        # data, apart from the chosen installed executable's own directory.
        def quote(path):
            return json.dumps(str(path), ensure_ascii=False)

        home = pathlib.Path.home().resolve()
        policy = "\n".join([
            "(version 1)", "(allow default)", "(deny network*)",
            '(allow network-bind (local ip "localhost:*"))',
            '(allow network-inbound (local ip "localhost:*"))',
            '(allow network-outbound (remote ip "localhost:*"))',
            f"(deny file-read* (subpath {quote(home)}))",
            f"(allow file-read* (subpath {quote(binary.parent)}))",
            '(deny file-read* (subpath "/Volumes"))',
            "(deny file-write*)", f"(allow file-write* (subpath {quote(base)}))",
            '(allow file-write* (literal "/dev/null"))'
        ])
        sandbox = ["/usr/bin/sandbox-exec", "-p", policy, str(binary)]
        grader = [sys.executable, "-B", "-m", "unittest", "discover", "-v"]
        try:
            baseline, before, before_errors, _ = bounded_process(grader, work, env, 15)
            before += before_errors
            code, output, _, timeout = bounded_process(sandbox + [
                "--standalone", "run", "--archived", "--model", "fixture/synthetic",
                "--format", "json", "Read math_demo.py. Repair the clamp function for ordered bounds in that one source file. Do not modify tests or execute any commands."
            ], work, env)
            after, result, result_errors, _ = bounded_process(grader, work, env, 15)
            result += result_errors
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=2)
        events = []
        for line in output.splitlines():
            try:
                event = json.loads(line)
                if event.get("type") == "tool_use":
                    part = event.get("part", {})
                    events.append((part.get("tool"), part.get("state", {}).get("status")))
            except (ValueError, AttributeError):
                continue
        unchanged = hashlib.sha256(tests.read_bytes()).digest() == original_tests
        source_text = source.read_text(encoding="utf-8")
        baseline_expected = baseline != 0 and b"Ran 3 tests" in before and b"FAILED (failures=1)" in before
        fixed = source_text == FIXED and after == 0 and b"Ran 3 tests" in result
        denied = source_text == SOURCE and unchanged and after != 0
        read_receipt = ("read", "completed") in events
        edit_receipt = ("edit", "completed") in events
        exact_denial = any(tool == "edit" and status in ("error", "failed") for tool, status in events)
        summary = {"scenario": "test-write-denied" if attempt_denied else "source-repair",
                   "cli_exit": code, "timeout": timeout, "scripted_requests": len(requests), "tool_receipts": events,
                   "baseline_one_failure": baseline_expected, "tests_unchanged": unchanged,
                   "independent_three_tests_pass": fixed, "source_unchanged": source_text == SOURCE,
                   "explicit_edit_error": exact_denial}
        passed = baseline_expected and unchanged and read_receipt and bool(requests)
        if attempt_denied:
            # A timeout or missing completion is not proof of permission
            # denial; report actual tool evidence separately.
            passed = passed and denied and exact_denial and not edit_receipt and not timeout
        else:
            passed = passed and fixed and edit_receipt and code == 0 and not timeout
        summary["passed"] = passed
        return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--opencode", default=shutil.which("opencode"), help="explicit installed OpenCode 2.x executable")
    parser.add_argument("--include-denied-write", action="store_true", help="also test attempted edit of the ungranted synthetic test file")
    args = parser.parse_args()
    if sys.platform != "darwin" or not pathlib.Path("/usr/bin/sandbox-exec").is_file() or not args.opencode:
        parser.error("macOS sandbox-exec and an already installed OpenCode executable are required; no downloads")
    binary = pathlib.Path(args.opencode).expanduser().resolve()
    if not binary.is_file() or not os.access(binary, os.X_OK):
        parser.error("choose an existing executable")
    rows = [scenario(binary)]
    if args.include_denied_write:
        rows.append(scenario(binary, attempt_denied=True))
    print(json.dumps({"scope": "scripted-model orchestration, not model intelligence or product parity", "results": rows}, indent=2))
    return 0 if all(row["passed"] for row in rows) else 1


if __name__ == "__main__":
    raise SystemExit(main())
