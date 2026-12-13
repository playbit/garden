#!/usr/bin/env python3
"""K4 on two disposable disks. Measure complete rounds, including OVER both ways."""

from contextlib import ExitStack
from pathlib import Path
import re
import select
import socket
import struct
import subprocess
import tempfile
import time

BUILD = Path("_build")


def garden(instance, command, *args):
    return subprocess.check_output([BUILD / "garden", command, "-n", instance, *args],
                                   text=True, timeout=90)


def console(instance):
    text = (BUILD / f"{instance}.console").read_text(errors="replace")
    return text.rsplit("bedrock: mounted share garden at /garden", 1)[-1]


def link(instances, cut):
    with ExitStack() as cleanup:
        peers = []
        for name in instances:
            peer = cleanup.enter_context(socket.socket(socket.AF_UNIX))
            peer.settimeout(5)
            peer.connect(str(BUILD / f"{name}.peer.sock"))
            peers.append(peer)
        start = last = time.monotonic()
        counts = [0, 0]
        pending = [bytearray(), bytearray()]
        turns = [0, 0]
        settled = False
        while time.monotonic() - start < 30:
            ready = select.select(peers, [], [], .05)[0]
            for peer in ready:
                i = peers.index(peer)
                data = peer.recv(65536)
                if not data:
                    raise RuntimeError("peer closed during replication")
                # Interrupt the first large reply before BYE can commit the pull.
                if cut and counts[i] + len(data) >= 14000:
                    peers[1 - i].sendall(data[:14000 - counts[i]])
                    print("interrupted after 14000 bytes")
                    return
                if settled:
                    raise RuntimeError("unexpected traffic after settling")
                counts[i] += len(data)
                frames = pending[i]
                frames.extend(data)
                while len(frames) >= 8:
                    size, kind = struct.unpack_from("<IH", frames)
                    if size < 8:
                        raise RuntimeError("invalid frame length")
                    if len(frames) < size:
                        break
                    if kind == 104:
                        turns[i] += 1
                    del frames[:size]
                peers[1 - i].sendall(data)
                last = time.monotonic()
            quiet = time.monotonic() - last
            if quiet >= .4:
                if any(pending) or not turns[0] or turns[0] != turns[1]:
                    raise RuntimeError(f"incomplete frames or missing OVER, turns {turns}")
                settled = True
            if quiet >= 1.4:
                if cut:
                    raise RuntimeError("no large reply")
                print(f"link to last byte {(last - start) * 1000:.2f} ms, bytes {counts}, "
                      "quiet for 1 s after 400 ms settling")
                return
        raise RuntimeError("peers did not settle")


def run(interrupt):
    with ExitStack() as disks:
        names = []
        for _ in range(2):
            disk = tempfile.NamedTemporaryFile(dir=BUILD, prefix="kvr", suffix=".store.img",
                                               delete=False)
            with disk:
                disk.truncate(2 << 30)
            path = Path(disk.name)
            disks.callback(path.unlink, missing_ok=True)
            names.append(path.name.removesuffix(".store.img"))
        for boot in range(1, 3 if interrupt else 5):
            with ExitStack() as guests:
                for name in names:
                    guests.callback(garden, name, "halt")
                    garden(name, "boot", "offscreen=1", "service=0", "gateway=0", "replicator=1",
                           "_build/apps/gateway.g.bin", "_build/apps/replicator.g.bin",
                           "_build/tests/kvrbench.bin")
                    deadline = time.monotonic() + 20
                    ready = "replicator: cell 2 ended" if boot <= 2 else "kvrbench: staying"
                    while ready not in console(name):
                        if time.monotonic() >= deadline:
                            raise RuntimeError(console(name)[-3000:])
                        time.sleep(.02)
                cut = interrupt and boot == 1
                link(names, cut)
                if cut:
                    continue
                rows = 1010 if interrupt else 1000 if boot % 2 else 10
                roots = set()
                for name in names:
                    log = console(name)
                    if "fault:" in log or "FAILED" in log or f"pulled {rows} entries" not in log:
                        raise RuntimeError(log[-3000:])
                    if boot <= 2:
                        roots.add(re.search(r"pulled .*?, root ([0-9a-f]+)", log)[1])
                    elif f": {4020 if boot == 3 else 4040} in the tree" not in log:
                        raise RuntimeError(log[-3000:])
                    print(next(s for s in garden(name, "cells").splitlines() if s.startswith("cell 1:")))
                    for line in log.splitlines():
                        if line.startswith(("kvrbench:", "replicator: pulled")):
                            print(line)
                if len(roots) > 1:
                    raise RuntimeError(f"different root prefixes {roots}")


if __name__ == "__main__":
    run(True)
    run(False)
