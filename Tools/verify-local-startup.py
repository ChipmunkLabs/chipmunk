#!/usr/bin/env python3
"""Verify the real packaged UI's keyless local route, using only a loopback stub."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import secrets
import subprocess
import threading

p = argparse.ArgumentParser()
p.add_argument("app", type=Path)
args = p.parse_args()
exe = args.app.absolute() / "Contents/MacOS/Chipmunk"
if not exe.is_file():
    p.exit(1, "Missing packaged executable.\n")
token = secrets.token_hex(16)
prefix = "/" + token
lock = threading.Lock()
state = {"phase": None, "dispatches": 0, "errors": 0}
catalogs = {
    "normal": {"data": [{"id":"fixture-a"},{"id":"fixture-b"}]},
    "missing": {"data": [{"id":"fixture-a"}]},
    "empty": {"data": []},
    "malformed": {"data": [{"id":""}]},
}

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def respond(self, status, body=b"", content_type="text/plain"):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def reject(self):
        with lock:
            state["errors"] += 1
        self.respond(400)

    def do_GET(self):
        if self.path != prefix + "/v1/models" or self.headers.get("Authorization"):
            self.reject()
            return
        with lock:
            result = catalogs.get(state["phase"])
        if result is None:
            self.reject()
            return
        self.respond(200, json.dumps(result).encode(), "application/json")

    def do_POST(self):
        if self.headers.get("Authorization"):
            self.reject()
            return
        if self.path.startswith(prefix + "/fixture/"):
            phase = self.path.rsplit("/", 1)[-1]
            if phase not in catalogs:
                self.reject()
                return
            with lock:
                state["phase"] = phase
            self.respond(200, f"chipmunk-fixture:{token}:{phase}".encode())
            return
        if self.path != prefix + "/v1/chat/completions":
            self.reject()
            return
        try:
            size = int(self.headers.get("Content-Length", "-1"))
            if not 0 < size <= 65536:
                raise ValueError()
            body = json.loads(self.rfile.read(size))
            messages = body["messages"]
            valid = (body["model"] == "fixture-b" and body["stream"] is True
                     and [m["content"] for m in messages if m["role"] == "user"] == ["synthetic startup check"])
        except (ValueError, TypeError, KeyError):
            self.reject()
            return
        with lock:
            state["dispatches"] += 1
            valid = valid and state["phase"] == "normal"
        if not valid:
            self.reject()
            return
        response = (
            'data: {"choices":[{"delta":{"content":"local fixture"}}]}\n\n'
            'data: {"choices":[{"delta":{"content":" reply"}}]}\n\n'
            'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\n'
            'data: {"choices":[],"usage":{"prompt_tokens":14,"completion_tokens":3}}\n\n'
            'data: [DONE]\n\n'
        ).encode()
        self.respond(200, response, "text/event-stream")

with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        run = subprocess.run([str(exe), "--temporary-library", "--verify-local-startup",
                              str(server.server_port), token], capture_output=True, timeout=75)
    except subprocess.TimeoutExpired:
        p.exit(1, "Packaged local startup diagnostic timed out; no retry.\n")
    finally:
        server.shutdown()
        thread.join(timeout=3)

marker = "CHIPMUNK_LOCAL_STARTUP_DIAGNOSTIC:"
rows = [line[len(marker):] for line in run.stdout.decode(errors="replace").splitlines() if line.startswith(marker)]
if run.returncode != 0 or len(rows) != 1:
    p.exit(1, "App did not return a unique startup result.\n")
report = json.loads(rows[0])
expected = ["safeProfile","initialCatalog","streamSaved","modelMissingBlocked","emptyBlocked","malformedBlocked","restoration","reopenedHistory","usageReceipt","passed"]
if any(report.get(key) is not True for key in expected) or state["dispatches"] != 1 or state["errors"] != 0:
    p.exit(1, f"Startup diagnostic failed: {json.dumps(report, sort_keys=True)}, dispatch count {state['dispatches']}, fixture errors {state['errors']}\n")
print("Actual packaged local connection, exact streaming selection, no-silent-fallback, reopened history and provider-reported usage verified; one synthetic HTTP model request, no real model.")
