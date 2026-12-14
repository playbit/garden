"""Use the stationary EDR scene from tests/edr.py. Pass its agent socket."""
import socket
import struct
import sys
from concurrent.futures import ThreadPoolExecutor

from portbench import DONE, PING, PIXELS, PONG, RECORD_MAX, SHOT, SHOT_TAKEN, record, send


def connect():
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(10)
    s.connect(sys.argv[1])
    return s


def begin(s, rect):
    send(s, SHOT, struct.pack("<4H", *rect))
    kind, header = record(s)
    assert kind == SHOT_TAKEN and len(header) == 56
    x, y, w, h = struct.unpack_from("<4H", header, 32)
    if any(rect):
        assert (x, y, w, h) == rect
    assert 0 < w * h <= 0x400000 and struct.unpack_from("<I", header, 48)[0] == 2
    return w, h


def finish(s, w, h):
    row = 8 * w
    pixels = bytearray()
    while len(pixels) < h * row:
        kind, data = record(s)
        assert kind == PIXELS and 0 < len(data) <= RECORD_MAX and len(data) % row == 0
        pixels.extend(data)
    assert len(pixels) == h * row
    assert record(s) == (DONE, struct.pack("<IIq", SHOT, 0, h))
    return pixels


def capture(s, rect):
    return finish(s, *begin(s, rect))


def check(s, rect, expected):
    for _ in range(4):
        assert capture(s, rect) == expected


def main():
    whole, crop = (0, 0, 0, 0), (0, 0, 3, 3)
    with connect() as a, connect() as b, ThreadPoolExecutor(2) as jobs:
        frame = capture(a, whole)
        probes = capture(b, crop)
        assert len(frame) > 4 << 20
        # Leave the first connection unread while the other clients finish.
        with connect() as slow:
            size = begin(slow, whole)
            left = jobs.submit(check, a, whole, frame)
            right = jobs.submit(check, b, crop, probes)
            left.result()
            right.result()
            assert finish(slow, *size) == frame
        with connect() as gone:
            begin(gone, whole)
            assert record(gone)[0] == PIXELS
        send(a, PING, b"12345678")
        assert record(a) == (PONG, b"12345678")
        assert capture(b, crop) == probes
    print("shot: ok")


if __name__ == "__main__":
    main()
