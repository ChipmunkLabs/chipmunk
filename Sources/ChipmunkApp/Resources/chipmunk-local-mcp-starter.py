#!/usr/bin/env python3
"""Chipmunk developer starter — synthetic, manual, loopback-only.

Run this yourself in a terminal. It is not launched by Chipmunk. The example
only echoes synthetic input and stores 32 disposable notes in process memory.
It never opens files, runs commands, contacts accounts, or fetches URLs.
"""
import argparse
import base64
import json
import re
from http.server import BaseHTTPRequestHandler, HTTPServer

LEGACY = "2025-11-25"
MODERN = "2026-07-28"
SERVER = {"name": "Chipmunk developer starter", "version": "2"}
CAPS = {"tools": {}, "resources": {}, "prompts": {}}
HELP_URI = "starter://synthetic/help"
NOTE_URI_TEMPLATE = "starter://synthetic/note/{key}"
PROMPT = "review_synthetic"


def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate object member")
        result[key] = value
    return result


def reject_constant(_value):
    raise ValueError("nonfinite JSON number")


def decode_wire(value):
    if value is not None and value.startswith("=?base64?") and value.endswith("?="):
        return base64.b64decode(value[9:-2], validate=True).decode("utf-8")
    return value


def bounded_text(value, lower, upper):
    return isinstance(value, str) and lower <= len(value.encode("utf-8")) <= upper


def read_result(text, error=False):
    return {"content": [{"type": "text", "text": text}], "isError": error}


class Handler(BaseHTTPRequestHandler):
    modern = False
    legacy_initialized = False
    legacy_handshake_started = False
    notes = {}

    def log_message(self, *_args):
        # Never log argument values, resource contents or private headers.
        pass

    def reply(self, status, data=None):
        body = b"" if data is None else json.dumps(data, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    @classmethod
    def tools(cls):
        text = {"type": "string", "minLength": 1, "maxLength": 1024}
        key = {"type": "string", "minLength": 1, "maxLength": 64}
        echo = dict(text)
        if cls.modern:
            echo["x-mcp-header"] = "Echo-Text"
            key["x-mcp-header"] = "Note-Key"
        return [
            {"name": "echo_synthetic", "description": "Echo short synthetic text.", "inputSchema":
             {"type": "object", "properties": {"text": echo}, "required": ["text"], "additionalProperties": False},
             "annotations": {"readOnlyHint": True, "openWorldHint": False}},
            {"name": "create_synthetic_note", "description": "Create an in-memory synthetic note. Existing keys are rejected.",
             "inputSchema": {"type": "object", "properties": {"key": key, "text": text}, "required": ["key", "text"], "additionalProperties": False},
             "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": False, "openWorldHint": False}},
            {"name": "read_synthetic_note", "description": "Read an in-memory synthetic note.",
             "inputSchema": {"type": "object", "properties": {"key": key}, "required": ["key"], "additionalProperties": False},
             "annotations": {"readOnlyHint": True, "openWorldHint": False}},
        ]

    @classmethod
    def invoke(cls, name, args):
        if not isinstance(args, dict):
            raise ValueError()
        if name == "echo_synthetic":
            if set(args) != {"text"} or not bounded_text(args["text"], 1, 1024):
                raise ValueError()
            return read_result("Synthetic echo: " + args["text"])
        if name not in ("create_synthetic_note", "read_synthetic_note"):
            raise ValueError()
        key = args.get("key")
        if not isinstance(key, str) or not re.fullmatch(r"[A-Za-z0-9._-]{1,64}", key):
            return read_result("Invalid synthetic key", True)
        if name == "create_synthetic_note":
            if set(args) != {"key", "text"} or not bounded_text(args["text"], 1, 1024):
                raise ValueError()
            if key in cls.notes:
                return read_result("Already exists; left unchanged", True)
            if len(cls.notes) >= 32:
                return read_result("Disposable note store is full", True)
            cls.notes[key] = args["text"]
            return read_result("Created synthetic note " + key)
        if set(args) != {"key"}:
            raise ValueError()
        if key not in cls.notes:
            return read_result("No synthetic note", True)
        return read_result("Synthetic note " + key + ": " + cls.notes[key])

    def validate_request_headers(self):
        expected = "127.0.0.1:" + str(self.server.server_port)
        if self.headers.get_all("Host", []) != [expected]:
            raise ValueError()
        if any(self.headers.get_all(name, []) for name in ("Origin", "Authorization", "Cookie", "Proxy-Authorization", "Transfer-Encoding")):
            raise ValueError()
        lengths = self.headers.get_all("Content-Length", [])
        types = self.headers.get_all("Content-Type", [])
        if len(lengths) != 1 or len(types) != 1 or types[0].split(";", 1)[0].strip().lower() != "application/json":
            raise ValueError()
        if not re.fullmatch(r"[0-9]{1,5}", lengths[0]):
            raise ValueError()
        length = int(lengths[0])
        if not 0 < length <= 64 * 1024:
            raise ValueError()
        return length

    def modern_headers(self, method, params):
        meta = params.get("_meta")
        if (not isinstance(meta, dict)
                or meta.get("io.modelcontextprotocol/protocolVersion") != MODERN
                or meta.get("io.modelcontextprotocol/clientCapabilities") != {}
                or self.headers.get_all("MCP-Protocol-Version", []) != [MODERN]
                or self.headers.get_all("Mcp-Method", []) != [method]
                or self.headers.get_all("Mcp-Session-Id", [])):
            raise ValueError()
        source = params.get("uri") if method == "resources/read" else params.get("name")
        if method in ("tools/call", "resources/read", "prompts/get"):
            supplied = self.headers.get_all("Mcp-Name", [])
            if len(supplied) != 1 or decode_wire(supplied[0]) != source:
                raise ValueError()
        elif self.headers.get_all("Mcp-Name", []):
            raise ValueError()
        expected = {}
        if method == "tools/call":
            args = params.get("arguments")
            if not isinstance(args, dict):
                raise ValueError()
            if source == "echo_synthetic" and "text" in args:
                expected["mcp-param-echo-text"] = args["text"]
            elif source in ("create_synthetic_note", "read_synthetic_note") and "key" in args:
                expected["mcp-param-note-key"] = args["key"]
        actual = {}
        for key, value in self.headers.items():
            normalized = key.lower()
            if normalized.startswith("mcp-param-"):
                if normalized in actual:
                    raise ValueError()
                actual[normalized] = decode_wire(value)
        if actual != expected:
            raise ValueError()

    def handle_method(self, method, params):
        if self.modern:
            self.modern_headers(method, params)
            if method == "server/discover":
                result = {"supportedVersions": [MODERN], "capabilities": CAPS}
            else:
                result = self.operation(method, params)
            result["resultType"] = "complete"
            result["_meta"] = {"io.modelcontextprotocol/serverInfo": SERVER}
            if method in ("server/discover", "tools/list", "resources/list", "resources/templates/list", "resources/read", "prompts/list"):
                result.update({"ttlMs": 0, "cacheScope": "private"})
            return result
        if method == "initialize":
            if params.get("protocolVersion") != LEGACY:
                raise ValueError()
            type(self).legacy_initialized = False
            type(self).legacy_handshake_started = True
            return {"protocolVersion": LEGACY, "capabilities": CAPS, "serverInfo": SERVER}
        if not type(self).legacy_initialized:
            raise ValueError()
        return self.operation(method, params)

    def operation(self, method, params):
        if method == "tools/list":
            return {"tools": self.tools()}
        if method == "tools/call":
            return self.invoke(params["name"], params["arguments"])
        if method == "resources/list":
            return {"resources": [{"uri": HELP_URI, "name": "Synthetic help", "mimeType": "text/plain"}]}
        if method == "resources/read" and params.get("uri") == HELP_URI:
            return {"contents": [{"uri": HELP_URI, "mimeType": "text/plain", "text": "Disposable local starter. No files, accounts, commands, or URLs are accessed."}]}
        if method == "resources/templates/list":
            return {"resourceTemplates": [{"uriTemplate": NOTE_URI_TEMPLATE, "name": "Disposable synthetic note", "mimeType": "text/plain"}]}
        if method == "resources/read":
            uri = params.get("uri")
            match = re.fullmatch(r"starter://synthetic/note/([A-Za-z0-9._-]{1,64})", uri) if isinstance(uri, str) else None
            if not match or match.group(1) in (".", ".."):
                raise ValueError()
            key = match.group(1)
            text = type(self).notes.get(key)
            if text is None:
                raise ValueError()
            return {"contents": [{"uri": uri, "mimeType": "text/plain", "text": text}]}
        if method == "prompts/list":
            return {"prompts": [{"name": PROMPT, "description": "A synthetic review template", "arguments": [{"name": "topic", "required": True}]}]}
        if method == "prompts/get" and params.get("name") == PROMPT:
            args = params.get("arguments")
            if not isinstance(args, dict) or set(args) != {"topic"} or not bounded_text(args["topic"], 1, 1024):
                raise ValueError()
            return {"messages": [{"role": "user", "content": {"type": "text", "text": "Synthetic review topic: " + args["topic"]}}]}
        raise ValueError()

    def do_POST(self):
        try:
            if self.path != "/mcp":
                raise ValueError()
            length = self.validate_request_headers()
            packet = json.loads(self.rfile.read(length), object_pairs_hook=strict_object, parse_constant=reject_constant)
            if (not isinstance(packet, dict) or not set(packet).issubset({"jsonrpc", "id", "method", "params"})
                    or packet.get("jsonrpc") != "2.0" or not isinstance(packet.get("method"), str)):
                raise ValueError()
            params = packet.get("params", {})
            if not isinstance(params, dict):
                raise ValueError()
            method = packet["method"]
            if not self.modern and method == "notifications/initialized" and "id" not in packet:
                if not type(self).legacy_handshake_started:
                    raise ValueError()
                type(self).legacy_initialized = True
                self.reply(202)
                return
            if not self.modern and method == "notifications/cancelled" and "id" not in packet:
                self.reply(202)
                return
            request_id = packet.get("id")
            if type(request_id) is not int:
                raise ValueError()
            result = self.handle_method(method, params)
            self.reply(200, {"jsonrpc": "2.0", "id": request_id, "result": result})
        except (ValueError, KeyError, TypeError, UnicodeError):
            self.reply(400)

    def do_GET(self):
        self.reply(405)

    def do_DELETE(self):
        self.reply(405)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--modern", action="store_true", help="use explicit stateless MCP 2026-07-28")
    args = parser.parse_args()
    if not 1024 <= args.port <= 65535:
        parser.error("choose an unprivileged port from 1024 through 65535")
    Handler.modern = args.modern
    with HTTPServer(("127.0.0.1", args.port), Handler) as server:
        print(f"Disposable starter at http://127.0.0.1:{server.server_port}/mcp ({MODERN if args.modern else LEGACY})", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
