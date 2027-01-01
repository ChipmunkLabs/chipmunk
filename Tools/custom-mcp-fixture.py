#!/usr/bin/env python3
"""Disposable loopback-only MCP qualification fixture; no user data or tools.

Default behavior stays echo-only. --notes adds a small, process-memory-only
read/create utility to exercise actual reviewed read/write workflows. It has
no file, account, shell, export or external network capability.
"""
import argparse
import base64
import json
import re
from http.server import BaseHTTPRequestHandler, HTTPServer


class Handler(BaseHTTPRequestHandler):
    calls = 0
    writes = 0
    notes_enabled = False
    modern = False
    resources_enabled = False
    resources_only = False
    resource_reads = 0
    prompts_enabled = False
    prompts_only = False
    prompt_gets = 0
    protocol = "2026-07-28"
    notes = {}

    def log_message(self, *args):
        pass

    def reply(self, status, data=None):
        body = b"" if data is None else json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(body)

    @classmethod
    def descriptors(cls):
        key = {"type": "string", "minLength": 1, "maxLength": 64}
        tools = [{"name": "echo_fixture", "description": "Echo synthetic input only",
                  "inputSchema": {"type": "object", "properties": {"text": {"type": "string"}}, "required": ["text"]}}]
        if cls.notes_enabled:
            tools.extend([
                {"name": "write_note_fixture", "description": "Create a new in-memory synthetic note; rejects existing keys",
                 "inputSchema": {"type": "object", "properties": {"key": key, "text": {"type": "string", "minLength": 1, "maxLength": 4096}},
                                 "required": ["key", "text"], "additionalProperties": False},
                 "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": False, "openWorldHint": False}},
                {"name": "read_note_fixture", "description": "Read a previously created in-memory synthetic note",
                 "inputSchema": {"type": "object", "properties": {"key": key}, "required": ["key"], "additionalProperties": False},
                 "annotations": {"readOnlyHint": True, "openWorldHint": False}},
            ])
        if cls.modern:
            tools[0]["inputSchema"]["properties"]["text"]["x-mcp-header"] = "Echo-Text"
            key["x-mcp-header"] = "Note-Key"
            tools.append({"name": "invalid_header_fixture", "description": "Invalid header mapping, not invokable",
                          "inputSchema": {"type": "object", "properties": {"text": {"type": "string", "x-mcp-header": "not a token"}}}})
        return tools

    @classmethod
    def capabilities(cls):
        caps = {} if cls.resources_only or cls.prompts_only else {"tools": {}}
        if cls.resources_enabled and not cls.prompts_only:
            caps["resources"] = {}
        if cls.prompts_enabled and not cls.resources_only:
            caps["prompts"] = {}
        return caps

    @classmethod
    def resource_descriptors(cls):
        if not cls.resources_enabled or cls.prompts_only:
            raise ValueError()
        return [
            {"uri": "https://fixture.invalid/not-fetched", "name": "Synthetic report", "description": "Returned only by the loopback fixture; no direct web fetch", "mimeType": "text/plain",
             "icons": [{"src": "https://fixture.invalid/not-loaded.png", "mimeType": "image/png"}]},
            {"uri": "fixture://synthetic/blob", "name": "Synthetic binary", "mimeType": "application/octet-stream"},
        ]

    @classmethod
    def resource_read(cls, uri):
        if not cls.resources_enabled or cls.prompts_only:
            raise ValueError()
        cls.resource_reads += 1
        if uri == "https://fixture.invalid/not-fetched":
            return {"contents": [{"uri": uri, "mimeType": "text/plain", "text": f"resource-read-{cls.resource_reads}: exact synthetic report"}]}
        if uri == "fixture://synthetic/blob":
            return {"contents": [{"uri": uri, "mimeType": "application/octet-stream", "blob": base64.b64encode(b"synthetic-withheld-binary").decode()}]}
        raise ValueError()

    @classmethod
    def prompt_descriptors(cls):
        if not cls.prompts_enabled or cls.resources_only:
            raise ValueError()
        return [{"name": "review_fixture", "title": "Synthetic review template", "description": "Synthetic text only; never automatically invoke a model",
                 "arguments": [{"name": "topic", "description": "Synthetic topic", "required": True},
                               {"name": "detail", "description": "Optional synthetic detail", "required": False}],
                 "icons": [{"src": "https://fixture.invalid/never-loaded.png", "mimeType": "image/png"}]}]

    @classmethod
    def prompt_get(cls, name, arguments):
        if not cls.prompts_enabled or cls.resources_only or name != "review_fixture" or not isinstance(arguments, dict):
            raise ValueError()
        if not set(arguments).issubset({"topic", "detail"}) or not isinstance(arguments.get("topic"), str) or not arguments["topic"]:
            raise ValueError()
        if any(not isinstance(value, str) or len(value) > 4096 for value in arguments.values()):
            raise ValueError()
        cls.prompt_gets += 1
        return {"description": "Disposable prompt response", "messages": [
            {"role": "user", "content": {"type": "text", "text": f"prompt-get-{cls.prompt_gets}: review {arguments['topic']}"}},
            {"role": "assistant", "content": {"type": "text", "text": "Synthetic example only"}},
            {"role": "user", "content": {"type": "resource", "resource": {"uri": "https://fixture.invalid/never-fetch", "mimeType": "text/plain", "text": "withheld-embedded-synthetic"}}},
        ]}

    @classmethod
    def result(cls, text, error=False):
        return {"content": [{"type": "text", "text": text}], "isError": error}

    @classmethod
    def invoke(cls, name, arguments):
        if not isinstance(arguments, dict):
            raise ValueError()
        cls.calls += 1
        if name == "echo_fixture":
            text = arguments["text"]
            if not isinstance(text, str) or len(text) > 4096:
                raise ValueError()
            return cls.result(f"call-{cls.calls}: {text.upper()}")
        if not cls.notes_enabled or name not in ("write_note_fixture", "read_note_fixture"):
            raise ValueError()
        key = arguments["key"]
        if not isinstance(key, str) or not re.fullmatch(r"[A-Za-z0-9._-]{1,64}", key):
            return cls.result("Invalid synthetic note key", True)
        if name == "write_note_fixture":
            if set(arguments) != {"key", "text"}:
                raise ValueError()
            text = arguments["text"]
            if not isinstance(text, str) or not 1 <= len(text) <= 4096:
                raise ValueError()
            if key in cls.notes:
                return cls.result("Synthetic note already exists; left unchanged", True)
            if len(cls.notes) >= 32:
                return cls.result("Synthetic note store is full", True)
            cls.notes[key] = text
            cls.writes += 1
            return cls.result(f"Created synthetic note {key}; successful-writes={cls.writes}")
        if set(arguments) != {"key"}:
            raise ValueError()
        if key not in cls.notes:
            return cls.result("No synthetic note for that key", True)
        return cls.result(f"Synthetic note {key}: {cls.notes[key]}; successful-writes={cls.writes}")

    def modern_result(self, request):
        method = request["method"]
        params = request["params"]
        meta = params["_meta"]
        if (self.headers.get("MCP-Protocol-Version") != self.protocol
                or self.headers.get("Mcp-Method") != method
                or self.headers.get("Mcp-Session-Id") is not None
                or meta.get("io.modelcontextprotocol/protocolVersion") != self.protocol
                or meta.get("io.modelcontextprotocol/clientCapabilities") != {}):
            raise ValueError()
        server = {"name": "Synthetic modern fixture", "version": "1"}
        stamp = {"io.modelcontextprotocol/serverInfo": server}
        if method == "server/discover":
            result = {"supportedVersions": [self.protocol], "capabilities": self.capabilities(),
                      "ttlMs": 0, "cacheScope": "private"}
        elif method == "tools/list":
            if self.resources_only or self.prompts_only:
                raise ValueError()
            result = {"tools": self.descriptors(), "ttlMs": 0, "cacheScope": "private"}
        elif method == "prompts/list":
            result = {"prompts": self.prompt_descriptors(), "ttlMs": 0, "cacheScope": "private"}
        elif method == "prompts/get":
            name, arguments = params["name"], params["arguments"]
            if self.headers.get("Mcp-Name") != name:
                raise ValueError()
            result = self.prompt_get(name, arguments)
        elif method == "resources/list":
            result = {"resources": self.resource_descriptors(), "ttlMs": 0, "cacheScope": "private"}
        elif method == "resources/read":
            uri = params["uri"]
            if self.headers.get("Mcp-Name") != uri:
                raise ValueError()
            result = self.resource_read(uri)
            result.update({"ttlMs": 0, "cacheScope": "private"})
        elif method == "tools/call":
            if self.resources_only or self.prompts_only:
                raise ValueError()
            name, arguments = params["name"], params["arguments"]
            if self.headers.get("Mcp-Name") != name or name == "invalid_header_fixture":
                raise ValueError()
            field = "text" if name == "echo_fixture" else "key"
            header = "Mcp-Param-Echo-Text" if field == "text" else "Mcp-Param-Note-Key"
            value = self.headers.get(header)
            if value is not None and value.startswith("=?base64?") and value.endswith("?="):
                value = base64.b64decode(value[9:-2], validate=True).decode("utf-8")
            if value != arguments[field]:
                raise ValueError()
            result = self.invoke(name, arguments)
        else:
            raise ValueError()
        result["resultType"] = "complete"
        result["_meta"] = stamp
        return result

    def do_POST(self):
        if self.path != "/mcp" or self.headers.get("Authorization") or self.headers.get("Cookie"):
            self.reply(400)
            return
        try:
            length = int(self.headers.get("Content-Length", 0))
            if not 0 < length <= 65536:
                raise ValueError()
            request = json.loads(self.rfile.read(length))
            method = request["method"]
            if self.modern:
                result = self.modern_result(request)
                self.reply(200, {"jsonrpc": "2.0", "id": request["id"], "result": result})
                return
            if method == "notifications/initialized":
                self.reply(202)
                return
            if method == "initialize":
                result = {"protocolVersion": "2025-11-25", "capabilities": self.capabilities(), "serverInfo": {"name": "Synthetic fixture", "version": "1"}}
            elif method == "tools/list":
                if self.resources_only or self.prompts_only:
                    raise ValueError()
                result = {"tools": self.descriptors()}
            elif method == "prompts/list":
                result = {"prompts": self.prompt_descriptors()}
            elif method == "prompts/get":
                params = request["params"]
                result = self.prompt_get(params["name"], params["arguments"])
            elif method == "resources/list":
                result = {"resources": self.resource_descriptors()}
            elif method == "resources/read":
                result = self.resource_read(request["params"]["uri"])
            elif method == "tools/call":
                if self.resources_only or self.prompts_only:
                    raise ValueError()
                params = request["params"]
                result = self.invoke(params["name"], params["arguments"])
            else:
                raise ValueError()
            self.reply(200, {"jsonrpc": "2.0", "id": request["id"], "result": result})
        except (ValueError, KeyError, TypeError):
            self.reply(400)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--notes", action="store_true", help="enable process-local synthetic note read/create tools")
    parser.add_argument("--modern", action="store_true", help="require explicit 2026-07-28 stateless protocol and mirrored headers")
    parser.add_argument("--resources", action="store_true", help="advertise disposable text/binary resources")
    parser.add_argument("--resources-only", action="store_true", help="advertise only resources, not tools")
    parser.add_argument("--prompts", action="store_true", help="advertise a disposable synthetic prompt template")
    parser.add_argument("--prompts-only", action="store_true", help="advertise only prompts, not tools or resources")
    args = parser.parse_args()
    if args.resources_only and args.prompts_only:
        parser.error("choose one capability-only mode")
    Handler.notes_enabled = args.notes
    Handler.modern = args.modern
    Handler.resources_enabled = args.resources or args.resources_only
    Handler.resources_only = args.resources_only
    Handler.prompts_enabled = args.prompts or args.prompts_only
    Handler.prompts_only = args.prompts_only
    with HTTPServer(("127.0.0.1", 0), Handler) as server:
        print(server.server_port, flush=True)
        server.serve_forever()
