"""Give the real MCP client an exit before STARTED without relying on VM timing."""
import json
from pathlib import Path
import socket
import struct
import subprocess
import uuid

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "_build"
PING, START, PONG, EXITED, DONE, STARTED = 1, 11, 101, 106, 107, 126


def record(kind, payload):
    return struct.pack("<II", kind, len(payload)) + payload


def receive(stream, expected):
    kind, length = struct.unpack("<II", stream.read(8))
    assert kind == expected, kind
    return stream.read(length)


def check(listener, name, startup, early):
    request = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
               "params": {"name": "garden_start", "arguments": {
                   "instance": name, "hash": "ab" * 32, "label": "quick", "wait": 1}}}
    with subprocess.Popen([BUILD / "garden", "mcp"], cwd=ROOT, text=True,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE) as mcp:
        try:
            mcp.stdin.write(json.dumps(request) + "\n")
            mcp.stdin.flush()
            conn, _ = listener.accept()
            with conn, conn.makefile("rb") as stream:
                conn.settimeout(5)
                conn.sendall(record(PONG, receive(stream, PING)))
                receive(stream, START)
                # Same slot and low 32 bits. A late end from the previous
                # occupant cannot satisfy this wait or supply its phase.
                old, current = 9, (1 << 32) + 9
                previous = record(EXITED, struct.pack("<IIq232sQ", 4, 0, 7, b"quick", old))
                fault = record(EXITED, struct.pack("<IIq232sQ", 4, 3 if startup else 1, -2, b"quick", current))
                started = record(STARTED, struct.pack("<IIQ", 4, 0, current))
                done = record(DONE, struct.pack("<IIq", START, 0, 4))
                conn.sendall(previous + (fault + started + done if early else started + done + fault))
                output, _ = mcp.communicate(timeout=5)
            reply = next(r for r in map(json.loads, output.splitlines()) if r.get("id") == 1)
            end = reply["result"]["structuredContent"]
            assert (end["cell"], end["incarnation"], end["code"]) == (4, current, -2), end
            assert end["start"] is startup, end
            assert end["how"] == ("faulted in its start" if startup else "faulted"), end
        finally:
            if mcp.poll() is None:
                mcp.kill()


if __name__ == "__main__":
    name = "quick" + uuid.uuid4().hex[:8]
    path = BUILD / (name + ".sock")
    with socket.socket(socket.AF_UNIX) as listener:
        listener.bind(str(path))
        try:
            listener.listen()
            listener.settimeout(5)
            for startup in (True, False):
                check(listener, name, startup, early=True)
                check(listener, name, startup, early=False)
            print("both fault phases before STARTED after slot reuse passed")
        finally:
            path.unlink()
