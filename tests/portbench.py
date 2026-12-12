#!/usr/bin/env python3
"""Times the agent port's bulk bytes from the Mac (docs/m6.md 2), with
nothing but the gateway behind it (docs/measurements/port-pulls.md).

  in    records of a type the gateway does not know, each answered with an
        ERROR once its whole payload is reassembled (src/sys/gateway.g, feed):
        bytes from the Mac to the gateway, and 24 bytes back a record.
  out   ROWS of a SHOT the gateway keeps, each answered with one PIXELS it
        copies from its own buffer, then DONE: bytes from the gateway to
        the Mac. Needs an instance that has presented a frame.
  ping  PING and PONG: what a record costs with no payload.

usage: portbench.py <socket> in <payload bytes> <records> [passes]
       portbench.py <socket> out <records> [passes]
       portbench.py <socket> ping <count> [passes]

  ./run.sh agent=1 incognito=1 compositor=0 gateway=1 gpu=2 \\
    _build/apps/compositor.g.bin _build/apps/gateway.g.bin _build/apps/gpu.g.bin \\
    _build/tests/inputbench.bin &
  python3 tests/portbench.py _build/garden.sock in 1048576 128 3
  python3 tests/portbench.py _build/garden.sock out 128 3
  _build/garden halt

A line a pass: the bytes, the seconds, MB/s of 1e6 bytes, and microseconds
per 4,000 bytes, a message of SYS_MSG_MAX. PORTBENCH_SOCKBUF is the size of
the socket's buffers, 1 MiB as garden's without it (host/macos/cli/port.swift);
0 leaves them as macOS gives them, 8 KiB.
"""
import os
import socket
import struct
import sys
import time

PING, SHOT, ROWS = 1, 20, 21
PONG, EXITED, DONE, ERROR, SHOT_TAKEN, PIXELS, WAITING = 101, 106, 107, 108, 113, 114, 200
UNKNOWN = 99  # no record of the gateway's: ERROR, AGENT_E_TYPE
RECORD_MAX = 1 << 20  # AGENT_RECORD_MAX
RGBA16F = 2  # AGENT_SHOT_RGBA16F, eight bytes a pixel


def read_all(s, n):
    parts = []
    while n:
        b = s.recv(min(n, RECORD_MAX))
        if not b:
            raise SystemExit("the port closed")
        parts.append(b)
        n -= len(b)
    return b"".join(parts)


def record(s):
    """The next record that answers a request: its type and payload."""
    while True:
        kind, size = struct.unpack("<II", read_all(s, 8))
        payload = read_all(s, size) if size else b""
        if kind not in (EXITED, WAITING):  # unasked, or vzrun's about another client's turn
            return kind, payload


def send(s, kind, payload=b""):
    s.sendall(struct.pack("<II", kind, len(payload)) + payload)


def line(what, count, seconds):
    print(f"{what}: {count} bytes in {seconds:.4f} s, {count / seconds / 1e6:.1f} MB/s, "
          f"{seconds / (count / 4000) * 1e6:.2f} us per 4000 bytes", flush=True)


def bench_in(s, size, count):
    message = struct.pack("<II", UNKNOWN, size) + bytes(size)
    start = time.perf_counter()
    for _ in range(count):
        s.sendall(message)
        kind, payload = record(s)
        if kind != ERROR or struct.unpack("<IIII", payload) != (UNKNOWN, size, 1, 0):
            raise SystemExit(f"in: not the ERROR of an unknown type: type {kind}, {payload[:16].hex()}")
    line(f"in {size}x{count}", (size + 8) * count, time.perf_counter() - start)


def bench_out(s, count):
    send(s, SHOT, bytes(8))  # the whole display
    kind, shot = record(s)
    if kind != SHOT_TAKEN:
        raise SystemExit(f"out: no shot: type {kind}, {shot.hex()}: has the instance presented a frame?")
    # struct agent_shot: a struct sys_inspect_display of 32 bytes, the rectangle, latest, format
    width, height = struct.unpack_from("<HH", shot, 32 + 4)
    pixel_format, = struct.unpack_from("<I", shot, 32 + 8 + 8)
    row = width * (8 if pixel_format == RGBA16F else 4)
    rows = min(height, RECORD_MAX // row) if row else 0
    if record(s)[0] != DONE or rows == 0:
        raise SystemExit(f"out: a shot of {width}x{height}: has the instance presented a frame?")
    total = 0
    start = time.perf_counter()
    for _ in range(count):
        send(s, ROWS, struct.pack("<II", 0, rows))
        kind, pixels = record(s)
        if kind != PIXELS or len(pixels) != rows * row:
            raise SystemExit(f"out: not the PIXELS asked for: type {kind}, {len(pixels)} bytes")
        if record(s)[0] != DONE:
            raise SystemExit("out: no DONE after the PIXELS")
        total += len(pixels) + 8
    line(f"out {rows * row}x{count}", total, time.perf_counter() - start)


def bench_ping(s, count):
    start = time.perf_counter()
    for i in range(count):
        send(s, PING, struct.pack("<Q", i))
        if record(s)[0] != PONG:
            raise SystemExit("ping: no PONG")
    print(f"ping x{count}: {(time.perf_counter() - start) / count * 1e6:.1f} us per round trip", flush=True)


def main():
    if len(sys.argv) < 4 or sys.argv[2] not in ("in", "out", "ping"):
        raise SystemExit(__doc__)
    numbers = [int(a) for a in sys.argv[3:]]
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    buffers = int(os.environ.get("PORTBENCH_SOCKBUF", RECORD_MAX))
    if buffers:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, buffers)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, buffers)
    s.connect(sys.argv[1])
    send(s, PING, bytes(8))
    if record(s)[0] != PONG:
        raise SystemExit("no PONG: is a gateway behind the socket?")
    if sys.argv[2] == "in":
        if len(numbers) < 2 or numbers[0] > RECORD_MAX:
            raise SystemExit(__doc__)
        for _ in range(numbers[2] if len(numbers) > 2 else 1):
            bench_in(s, numbers[0], numbers[1])
    else:
        bench = bench_out if sys.argv[2] == "out" else bench_ping
        for _ in range(numbers[1] if len(numbers) > 1 else 1):
            bench(s, numbers[0])


if __name__ == "__main__":
    main()
