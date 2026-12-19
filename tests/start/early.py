"""Give the real MCP client a completion after DONE or during TREE without relying on VM timing."""
import json
from pathlib import Path
import socket
import struct
import subprocess
import uuid

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "_build"
PING, START, PONG, COMPLETED, DONE, STARTED = 1, 11, 101, 129, 107, 126


def record(kind, payload):
    return struct.pack("<II", kind, len(payload)) + payload


def receive(stream, expected):
    kind, length = struct.unpack("<II", stream.read(8))
    assert kind == expected, kind
    return stream.read(length)


def check(listener, name, startup, frame):
    client = frame != "none"
    request = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
               "params": {"name": "garden_start", "arguments": {
                   "instance": name, "hash": "ab" * 32, "label": "quick", "wait": 1, "client": client}}}
    with subprocess.Popen([BUILD / "garden", "mcp"], cwd=ROOT, text=True,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE) as mcp:
        try:
            mcp.stdin.write(json.dumps(request) + "\n")
            mcp.stdin.flush()
            conn, _ = listener.accept()
            with conn, conn.makefile("rb") as stream:
                conn.settimeout(5)
                conn.sendall(record(PONG, receive(stream, PING)))
                start = receive(stream, START)
                assert struct.unpack_from("<I", start, 32)[0] == 64 + int(client)
                current = (1 << 32) + 9
                target = struct.pack("<IIQ", 4, 0, current)
                fault = record(COMPLETED, target + struct.pack("<qQ", -2, not startup))
                accepted = record(STARTED, target) + record(DONE, struct.pack("<IIq", START, 0, 4))
                if frame == "buffered":
                    # Close before the TREE write. A whole result remains readable.
                    conn.sendall(accepted + fault)
                    stream.close()
                    conn.close()
                else:
                    conn.sendall(accepted)
                if client and frame != "buffered":
                    assert receive(stream, 7) == b""  # TREE is already in flight.
                    if frame == "ok":
                        conn.sendall(record(104, bytes(128)) + fault + record(DONE, struct.pack("<IIq", 7, 0, 0)))
                    elif frame == "refused":
                        conn.sendall(fault + record(DONE, struct.pack("<IIq", 7, 0, -1)))
                    else:
                        if frame == "closed":
                            conn.sendall(fault)
                        conn.shutdown(socket.SHUT_WR)
                        assert stream.read(1) == b""  # MCP retired the broken connection.
                elif not client:
                    conn.sendall(fault)
                output, _ = mcp.communicate(timeout=5)
            reply = next(r for r in map(json.loads, output.splitlines()) if r.get("id") == 1)
            end = reply["result"]["structuredContent"]
            assert (end["cell"], end["incarnation"]) == (4, current), end
            assert ("inspectionError" in end) == (frame in ("refused", "closed", "lost", "buffered")), end
            if frame == "lost":
                assert end["outcomeUnknown"] and "code" not in end, end
                return
            assert end["code"] == -2, end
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
                for frame in ("none", "ok", "refused", "closed", "lost", "buffered"):
                    check(listener, name, startup, frame)
            print("both fault phases after DONE and during TREE passed")
        finally:
            path.unlink()
