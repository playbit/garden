#!/usr/bin/env python3
"""Paired Pi 5 development images. One authenticated request per TCP connection."""
import errno
import fcntl
import ipaddress
import json
import os
from pathlib import Path
import secrets
import socket
import ssl
import struct
import sys
import time
import zlib

KEY = Path("_build/kms/debug.key")
STATS, PING, INPUT, CELLS, TREE, HALT, SHOT, LOG = 0, 1, 2, 5, 7, 8, 20, 36
PONG, CELL, HEADER, NODE, DONE, ERROR, LOG_DATA = 101, 102, 104, 105, 107, 108, 127


def check_address(ip):
    if not ipaddress.IPv4Address(ip).is_link_local:
        raise ValueError("expected a link-local IPv4 address")


def source_address(pi):
    # macOS may route 169.254/16 over Wi-Fi even with the cable up.
    # Query current IPv4 addresses, then bind the socket to the direct link.
    interface = os.getenv("PI5_INTERFACE")
    names = [interface] if interface else [name for _, name in socket.if_nameindex()]
    candidates = []
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        for name in names:
            # Darwin sys/sockio.h SIOCGIFADDR, struct ifreq.ifr_addr.sin_addr.
            req = struct.pack("16s16x", name.encode())
            try:
                addr = fcntl.ioctl(sock, 0xc0206921, req)
            except OSError as e:
                if e.errno not in (errno.EADDRNOTAVAIL, errno.ENXIO, errno.ENODEV):
                    raise
                continue
            ip = ipaddress.IPv4Address(addr[20:24])
            if ip.is_link_local and str(ip) != pi:
                candidates.append(str(ip))
    if not candidates:
        raise OSError("waiting for a link-local IPv4 address on the Pi cable")
    if len(candidates) != 1:
        raise ValueError("multiple link-local addresses, select the cable with PI5_INTERFACE=enN")
    return candidates[0]


def new_file(path):
    return os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb")


def request(kind, data=b""):
    pi, key = KEY.read_text().split()
    check_address(pi)
    mac = source_address(pi)
    secret = bytes.fromhex(key)
    if len(secret) != 32 or not getattr(ssl, "HAS_PSK", False):
        raise ValueError("requires a paired key and Python 3.13+ with OpenSSL PSK support")
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.minimum_version = context.maximum_version = ssl.TLSVersion.TLSv1_2
    # Only the paired PSK suite authenticates the endpoints. No certificates.
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    context.set_ciphers("PSK-AES256-GCM-SHA384")
    context.set_psk_client_callback(lambda hint: ("garden-mac", secret))
    with socket.create_connection((pi, 47155), 15, (mac, 0)) as sock:
        with context.wrap_socket(sock) as tls:
            if tls.cipher()[0] != "PSK-AES256-GCM-SHA384":
                raise ValueError("unexpected cipher")
            tls.sendall(struct.pack("<II", kind, len(data)) + data)
            reply = bytearray()
            while chunk := tls.recv(65536):
                reply.extend(chunk)
                if len(reply) > 12 << 20:
                    raise ValueError("oversized reply")
    rows = []
    offset = 0
    while offset < len(reply):
        tag, size = struct.unpack_from("<II", reply, offset)
        offset += 8
        payload = reply[offset:offset + size]
        offset += size
        if len(payload) != size or tag == ERROR:
            raise ValueError("short reply or gateway error")
        if tag == DONE:
            if offset != len(reply) or u32(payload) != kind or struct.unpack_from("<q", payload, 8)[0] < 0:
                raise ValueError("gateway refused request")
            return rows
        if offset == len(reply):
            if kind == PING and tag == PONG and payload == data:
                return True
            if kind == tag == STATS:
                return json.loads(payload)
            if kind == tag == SHOT:
                return payload
        rows.append((tag, payload))
    raise ValueError("incomplete response")


def u32(b, i=0):
    return struct.unpack_from("<I", b, i)[0]


def event(kind, code, value, x, y, *, touch=False):
    if not (0 <= x < 1280 and 0 <= y < 720 and 0 <= code <= 767):
        raise ValueError("input out of range")
    return struct.pack("<IIiii12xI204x", kind, code, value, x, y, touch)


def shot(path):
    src = request(SHOT)
    if len(src) != 1280 * 720 * 8:
        raise ValueError("wrong frame size")

    def encode(v):
        v = min(1, max(0, v))
        return int(.5 + 255 * (12.92 * v if v <= .0031308 else 1.055 * v ** (1 / 2.4) - .055))

    # Linear Display P3 to SDR, as in std/paint/sdr.wgsl.
    rgb = bytearray()
    for i, (r, g, b) in enumerate(struct.iter_unpack("<eee2x", src)):
        if i % 1280 == 0:
            rgb.append(0)
        rgb.extend((encode(1.22494018*r - .22494018*g), encode(-.04205695*r + 1.04205695*g),
                    encode(-.01963755*r - .07863605*g + 1.09827360*b)))

    def chunk(tag, body):
        return struct.pack(">I", len(body)) + tag + body + struct.pack(">I", zlib.crc32(tag + body))

    with new_file(path) as out:
        out.write(b"\x89PNG\r\n\x1a\n")
        out.write(chunk(b"IHDR", struct.pack(">IIBB3x", 1280, 720, 8, 2)))
        out.write(chunk(b"IDAT", zlib.compress(rgb)))
        out.write(chunk(b"IEND", b""))
    return dict(path=path, width=1280, height=720)


def main(cmd, *args):
    if cmd == "pair":
        pi, = args
        check_address(pi)
        with new_file(KEY) as out:
            out.write(f"{pi} {secrets.token_hex(32)}\n".encode())
        return True
    if cmd == "stats":
        return request(STATS)
    if cmd == "ping":
        return request(PING, secrets.token_bytes(8))
    if cmd == "reboot":
        request(HALT)
        return True
    if cmd == "shot":
        return shot(*args)
    if cmd in ("cells", "log"):
        cells = [dict(cell=u32(b), state=u32(b, 4), incarnation=str(struct.unpack_from("<Q", b, 32)[0]),
                      name=b[40:232].split(b"\0")[0].decode(errors="replace"))
                 for tag, b in request(CELLS) if tag == CELL]
        if cmd == "cells":
            return [c for c in cells if c["name"]]
        c = next(c for c in cells if c["cell"] == int(args[0]))
        target = struct.pack("<I4xQ", c["cell"], int(c["incarnation"]))
        buf = b"".join(b for tag, b in request(LOG, target) if tag == LOG_DATA)
        return dict(cell=c, lines=[buf[i+12:i+12+min(u32(buf, i+8), 256)].decode(errors="replace")
                                  for i in range(16, len(buf)-271, 272)])
    if cmd == "tree":
        rows = request(TREE)
        h = next(b for tag, b in rows if tag == HEADER)
        nodes = []
        for tag, b in rows:
            if tag == NODE:
                n, count = u32(b, 172), u32(b, 216)
                label = b[240+n-count:240+n].decode(errors="replace") if 0 < count <= n <= 256 else ""
                nodes.append(dict(cell=u32(b), id=u32(b, 48), parent=u32(b, 52), kind=u32(b, 56),
                                  rect=struct.unpack_from("<4f", b, 16), label=label))
        return dict(frame=str(struct.unpack_from("<Q", h)[0]), pointer=struct.unpack_from("<ff", h, 32),
                    cursor=bool(u32(h, 40)), nodes=nodes)
    if cmd == "key":
        return request(INPUT, event(4, int(args[0]), 1, 0, 0) + event(4, int(args[0]), 0, 0, 0))
    if cmd == "multitap":
        if not 2 <= len(args) <= 32 or len(args) % 2:
            raise ValueError("expected 1 to 16 x y pairs")
        # Two complete snapshots on the virtual panel, in one checked write.
        up = event(6, 0, 0, 0, 0)
        down = bytearray(up)
        for slot in range(len(args) // 2):
            x, y = map(int, args[2 * slot:2 * slot + 2])
            if not (0 <= x < 1280 and 0 <= y < 720):
                raise ValueError("contact out of range")
            struct.pack_into("<Iii", down, 40 + slot * 12, slot + 1, x, y)
        return request(INPUT, down + up)
    if cmd in ("move", "tap", "drag"):
        x, y, *end = map(int, args)
        move = event(1, 0, 0, x, y, touch=cmd == "tap")
        if cmd == "move":
            return request(INPUT, move)
        down = event(2, 1, 1, x, y, touch=cmd == "tap")
        if cmd == "tap":
            return request(INPUT, move + down + event(2, 1, 0, x, y, touch=True))
        a, b = end
        event(1, 0, 0, a, b)
        u, v = x, y
        try:
            request(INPUT, move + down)
            for i in range(1, 17):
                time.sleep(.06)
                u, v = round(x + (a-x)*i/16), round(y + (b-y)*i/16)
                request(INPUT, event(1, 0, 0, u, v))
        finally:
            request(INPUT, event(2, 1, 0, u, v))
        return True
    raise ValueError("expected pair, ping, stats, cells, log, tree, shot, move, tap, multitap, key, drag or reboot")


if __name__ == "__main__":
    print(json.dumps(main(*sys.argv[1:])))
