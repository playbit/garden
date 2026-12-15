"""Place slot reuse and unrelated EXITED records precisely around a Mac STOP."""
import json
from pathlib import Path
import socket
import struct
import subprocess
import uuid

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
PING, STOP, CELLS, PONG, CELL, EXITED, DONE = 1, 4, 5, 101, 102, 106, 107
OLD = (1 << 64) - 1
NEW = (1 << 32) - 1  # Same low bits.


def record(kind, data):
    return struct.pack("<II", kind, len(data)) + data


def done(request, result):
    return record(DONE, struct.pack("<IIq", request, 0, result))


def listing(state, incarnation):
    cell = struct.pack("<II24xQ216x", 4, state, incarnation)
    return record(CELL, cell) + done(CELLS, 1)


def receive(stream, expected):
    kind, size = struct.unpack("<II", stream.read(8))
    assert kind == expected, kind
    return stream.read(size)


def check(listener, name, tool, explicit, outcome):
    args = ["mcp"] if tool else ["stop", "-n", name, "4"] + ([str(OLD)] if explicit else [])
    with subprocess.Popen([BUILD / "garden", *args], cwd=ROOT, text=True, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE) as p:
        try:
            if tool:
                params = {"cell": 4, "instance": name}
                if explicit:
                    params["incarnation"] = OLD
                p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                          "params": {"name": "garden_stop", "arguments": params}}) + "\n")
                p.stdin.flush()
            conn, _ = listener.accept()
            with conn, conn.makefile("rb") as stream:
                conn.settimeout(5)
                conn.sendall(record(PONG, receive(stream, PING)))
                if not explicit:
                    receive(stream, CELLS)
                    conn.sendall(listing(4, OLD))  # A paused cell can be stopped.
                assert receive(stream, STOP) == struct.pack("<IIQ", 4, 0, OLD)
                if outcome == "stale":
                    conn.sendall(done(STOP, -1))
                else:
                    # The target exits before DONE, then the next occupant
                    # faults. Neither record answers an observer's STOP.
                    conn.sendall(record(EXITED, struct.pack("<IIq232sQ", 4, 0, 7, b"same", OLD))
                                 + done(STOP, 0))
                    receive(stream, CELLS)
                    if outcome == "incomplete":
                        conn.sendall(done(CELLS, 1))  # Missing CELL cannot prove absence.
                    else:
                        conn.sendall(listing(3, OLD))  # DONE still occupies the slot.
                        receive(stream, CELLS)
                        conn.sendall(record(EXITED, struct.pack("<IIq232sQ", 4, 3, -2, b"same", 1))
                                     + listing(1, NEW))
                output, error = p.communicate(timeout=5)
                assert not stream.read(1), "unexpected retry"
            if tool:
                r = next(v["result"] for v in map(json.loads, output.splitlines()) if v.get("id") == 1)
                assert not r["isError"], r
                data = r["structuredContent"]
                assert data["cell"] == 4 and data["incarnation"] == OLD and data["accepted"], r
                assert data["observedGone"] == (outcome == "gone"), r
                assert ("inspectionError" in data) == (outcome == "incomplete"), r
                assert not {"code", "how", "start", "fault"}.intersection(data), r
            elif outcome == "stale":
                assert p.returncode and "refused" in error and str(OLD) in error, error
            else:
                assert not p.returncode and str(OLD) in output and "is gone" in output, (output, error)
                assert "faulted" not in output and "exited" not in output, output
        finally:
            if p.poll() is None:
                p.kill()


if __name__ == "__main__":
    name = "stop" + uuid.uuid4().hex[:8]
    path = BUILD / (name + ".sock")
    with socket.socket(socket.AF_UNIX) as listener:
        listener.bind(str(path))
        try:
            listener.listen()
            listener.settimeout(5)
            for tool in (False, True):
                for explicit in (False, True):
                    check(listener, name, tool, explicit, "gone")
            check(listener, name, False, False, "stale")
            check(listener, name, True, True, "incomplete")
            print("exact STOP, stale target, early exit, reuse and incomplete inspection passed")
        finally:
            path.unlink()
