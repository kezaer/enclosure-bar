#!/usr/bin/env python3
"""Exercise the shipped stdio entry point. Query the socket only if the GUI is running."""
import json
import pathlib
import subprocess
import sys

binary = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else (
    pathlib.Path(__file__).resolve().parents[1] / "EnclosureBar.app/Contents/MacOS/enclosure-bar"
)
sock = pathlib.Path.home() / "Library/Application Support/Enclosure Bar/control.sock"
gui = subprocess.run(["pgrep", "-x", "enclosure-bar"], capture_output=True).returncode == 0 and sock.is_socket()
requests = [
    {"id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "test", "version": "1"}}},
    {"method": "notifications/initialized"},
    {"id": 2, "method": "tools/list"},
    {"id": 3, "method": "ping"},
    {"id": 4, "method": "tools/call", "params": {"name": "set_items", "arguments": {"items": []}}},
]
if gui:
    requests.append({"id": 5, "method": "tools/call", "params": {"name": "get_status"}})
stream = "".join(json.dumps(dict(jsonrpc="2.0", **req)) + "\n" for req in requests)
proc = subprocess.run([binary, "mcp"], input=stream, text=True, capture_output=True, timeout=20, check=True)
responses = [json.loads(line) for line in proc.stdout.splitlines()]
assert [r["id"] for r in responses] == [req["id"] for req in requests if "id" in req]
result = [r["result"] for r in responses]
assert result[0]["protocolVersion"] == "2025-06-18"
assert {t["name"] for t in result[1]["tools"]} == {
    "list_items", "begin_test_session", "set_items", "end_test_session", "wait_for_item", "click_item", "get_status",
    "save_preset", "apply_preset", "list_presets", "delete_preset",
}
assert result[2] == {} and result[3]["isError"]
if gui:
    status = result[4]
    if status.get("isError"):
        assert "disabled" in status["content"][0]["text"], status
    else:
        assert set(status["structuredContent"]["permissions"]) == {"accessibility", "screen_recording"}
print("MCP stdio passed" + (" with running app status" if gui else " (GUI offline)"))
