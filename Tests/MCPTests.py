#!/usr/bin/env python3
"""Exercise the actual stdio helper using a fresh local inbox, never the app's home."""

import base64
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import uuid

MODERN = "2026-07-28"
LEGACY = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
PREFIX = "io.modelcontextprotocol/"
VERSIONS = [MODERN] + LEGACY
TOOLS = ["liquid_guide", "liquid_validate", "liquid_preview", "liquid_create"]


def request(number, method, params=None, version=MODERN):
    fields = dict(params or {})
    if version is not None:
        fields["_meta"] = {PREFIX + "protocolVersion": version, PREFIX + "clientCapabilities": {}}
    return {"jsonrpc": "2.0", "id": number, "method": method, "params": fields}


def initialize(version):
    return request(1, "initialize", {"protocolVersion": version, "capabilities": {},
                                    "clientInfo": {"name": "local-smoke-test", "version": "1.0"}}, None)


def tool(number, name, args=None, version=MODERN):
    return request(number, "tools/call", {"name": name, "arguments": {} if args is None else args}, version)


def wire(message):
    if isinstance(message, bytes):
        return message
    return json.dumps(message, ensure_ascii=False, separators=(",", ":")).encode("utf-8")


def exchange(binary, home, messages):
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=str(home))
    result = subprocess.run([binary], input=b"\n".join(map(wire, messages)) + b"\n",
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, cwd=home, env=env, timeout=60)
    assert result.returncode == 0, (result.returncode, result.stderr[:300])
    assert result.stdout.endswith(b"\n")
    return [json.loads(line) for line in result.stdout.split(b"\n")[:-1]]


def success(reply, number, modern=True):
    assert reply["jsonrpc"] == "2.0" and reply["id"] == number and "error" not in reply
    result = reply["result"]
    if modern:
        assert result["resultType"] == "complete"
        assert result["_meta"][PREFIX + "serverInfo"]["name"]
    return result


def error(reply, code):
    assert reply["jsonrpc"] == "2.0" and "result" not in reply
    assert reply["error"]["code"] == code and reply["error"]["message"]


def verify_modern(binary, home):
    missing = request(4, "ping")
    del missing["params"]["_meta"][PREFIX + "clientCapabilities"]
    replies = exchange(binary, home, [
        request("first", "tools/list"), request(2, "server/discover"), request(3, "ping"),
        missing, request(5, "tools/list", version="2099-01-01"), request(6, "ping", version=None),
        request(7, "unknown"), tool(8, "unknown"), tool(9, "liquid_guide"),
        tool(10, "liquid_validate", {"design": "not-json"}), tool(11, "liquid_preview", []),
        request(True, "ping"), request(1.25, "ping"), request(None, "ping"),
        b'{"jsonrpc":', b'\xff', b'x' * 1048577, [request(18, "ping")],
        {"jsonrpc": "2.0", "method": "notifications/cancelled", "params": {"requestId": "old"}},
        request("after", "ping")
    ])
    assert len(replies) == 19
    listing = success(replies[0], "first")
    spec = success(replies[1], 2)
    assert "tools" in spec["capabilities"] and spec["supportedVersions"] == VERSIONS
    for result in [spec, listing]:
        assert result["cacheScope"] == "public" and result["ttlMs"] >= 0
    assert [t["name"] for t in listing["tools"]] == TOOLS
    for item in listing["tools"]:
        schema = item["inputSchema"]
        assert schema["type"] == "object" and schema["additionalProperties"] is False
        assert item["annotations"]["readOnlyHint"] == (item["name"] != "liquid_create")
        assert item["annotations"]["openWorldHint"] is False
        if item["name"] != "liquid_guide":
            assert schema["required"] == ["design"] and schema["properties"]["design"]["type"] == "object"
    success(replies[2], 3)
    for reply, code in zip(replies[3:8], [-32602, -32022, -32602, -32601, -32602]):
        error(reply, code)
    assert replies[4]["error"]["data"] == {"supported": VERSIONS, "requested": "2099-01-01"}
    guide = success(replies[8], 9)
    assert guide["content"][0]["text"] and not guide["isError"]
    example = json.loads(guide["content"][1]["text"])
    assert isinstance(example, dict)
    assert success(replies[9], 10)["isError"]
    for reply, code in zip(replies[10:18], [-32602, -32600, -32600, -32600, -32700, -32700, -32600, -32600]):
        error(reply, code)
    success(replies[-1], "after")
    return example


def verify_legacy(binary, home):
    notify = {"jsonrpc": "2.0", "method": "notifications/initialized"}
    for requested in LEGACY + ["1999-01-01"]:
        expected = requested if requested in LEGACY else LEGACY[0]
        messages = [initialize(requested), notify, request(2, "ping", version=None),
                    request(3, "tools/list", version=None), tool("guide", "liquid_guide", version=None)]
        if expected == "2025-03-26":
            messages.append([request(4, "ping", version=None), notify, request(5, "missing", version=None)])
        replies = exchange(binary, home, messages)
        assert len(replies) == len(messages) - 1
        init = success(replies[0], 1, False)
        assert init["protocolVersion"] == expected and init["serverInfo"]["name"]
        assert "tools" in init["capabilities"] and success(replies[1], 2, False) == {}
        assert [t["name"] for t in success(replies[2], 3, False)["tools"]] == TOOLS
        assert success(replies[3], "guide", False)["content"][0]["text"]
        if expected == "2025-03-26":
            assert len(replies[4]) == 2 and success(replies[4][0], 4, False) == {}
            error(replies[4][1], -32601)


def verify_tools(binary, home, inbox, example):
    valid = {"design": example}
    notify = tool(0, "liquid_create", valid)
    del notify["id"]
    create = wire(tool(8, "liquid_create", valid))
    duplicate = create.replace(b'"design":', b'"d\\u0065sign":{},"design":')
    trailing = create.replace(b'"design":' + wire(example), b'"design":' + wire(example)[:-1] + b',}')
    replies = exchange(binary, home, [
        notify, tool(1, "liquid_validate", valid), tool(2, "liquid_preview", valid),
        tool(3, "liquid_create", {}), tool(4, "liquid_create", dict(valid, path="bad")),
        tool(5, "liquid_create", {"design": {"name": "x" * (256 * 1024)}}),
        tool(6, "liquid_create", {"design": {"layers": "invalid"}}),
        tool(7, "liquid_guide", valid), duplicate, trailing, b'[' * 5000 + b']' * 5000
    ])
    assert len(replies) == 10 and not list(inbox.glob("*.json"))
    for reply in replies[7:]:
        error(reply, -32700)
    assert not success(replies[0], 1)["isError"]
    preview = success(replies[1], 2)
    assert not preview["isError"]
    image = next(part for part in preview["content"] if part["type"] == "image")
    assert image["mimeType"] == "image/png"
    png = base64.b64decode(image["data"], validate=True)
    assert png[:8] == b"\x89PNG\r\n\x1a\n" and png[12:16] == b"IHDR" and png[-8:-4] == b"IEND"
    size = struct.unpack(">II", png[16:24])
    assert min(size) > 0
    for i, reply in enumerate(replies[2:7], 3):
        failed = success(reply, i)
        assert failed["isError"] and failed["content"][0]["text"]
    created = success(exchange(binary, home, [tool("create", "liquid_create", valid)])[0], "create")
    assert not created["isError"]
    files = list(inbox.glob("*.json"))
    assert len(files) == 1
    ident = uuid.UUID(files[0].stem)
    message = created["content"][0]["text"]
    assert str(ident) in message.lower() and "Редактировать → ИИ" in message
    saved = json.loads(files[0].read_text())
    assert isinstance(saved, dict) and saved.get("name") == example.get("name")
    print("MCP stdio OK, versions", ", ".join(VERSIONS), "demo PNG", size, "one isolated inbox design")


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: python3 Tests/MCPTests.py /path/to/LiquidEngineMCP")
    binary = Path(sys.argv[1]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="liquid-engine-mcp-") as directory:
        home = Path(directory).resolve()
        inbox = home / "Library/Application Support/Liquid Engine/Studio/Inbox"
        example = verify_modern(binary, home)
        verify_legacy(binary, home)
        verify_tools(binary, home, inbox, example)
        samples = Path(__file__).resolve().parents[1] / "Examples"
        for filename in ("Polar-Night.json", "Blue-Hour.json"):
            design = json.loads((samples / filename).read_text())
            preview = exchange(binary, home, [tool(1, "liquid_preview", {"design": design})])[0]
            assert not success(preview, 1)["isError"], filename
        assert len(list(inbox.glob("*.json"))) == 1
        print("Both bundled example designs produced a preview without writing additional drafts.")


if __name__ == "__main__":
    main()
