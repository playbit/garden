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


def check_owner(log, rows, total):
    if (not re.search(rf"pulled {rows} entries .* through cell 2, {rows} applied there", log)
            or not re.search(rf"a notice at .*: {total} in the tree", log)):
        raise RuntimeError(log[-3000:])


def link(instances, cut, reload):
    def exchange(writer=None):
        start = last = time.monotonic()
        if writer is not None:
            garden(instances[writer], "load", "_build/tests/kvrbench.bin")
        counts = [0, 0]
        pending = [bytearray(), bytearray()]
        turns = [0, 0]
        changed = [False, False]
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
                    elif kind == 105:  # CHANGED
                        changed[i] = True
                    del frames[:size]
                peers[1 - i].sendall(data)
                last = time.monotonic()
            if writer is not None and not any(counts):
                continue  # garden load returns before the new owner commits
            quiet = time.monotonic() - last
            if quiet >= .4:
                if any(pending) or not turns[0] or turns[0] != turns[1]:
                    raise RuntimeError(f"incomplete frames or missing OVER, turns {turns}")
                if writer is not None and not changed[writer]:
                    raise RuntimeError(f"missing CHANGED from peer {writer}")
                settled = True
            if quiet >= 1.4:
                if cut:
                    raise RuntimeError("no large reply")
                event = "link" if writer is None else f"reload {writer}"
                print(f"{event} to last byte {(last - start) * 1000:.2f} ms, bytes {counts}, "
                      "quiet for 1 s after 400 ms settling")
                return
        raise RuntimeError("peers did not settle")

    with ExitStack() as cleanup:
        peers = []
        for name in instances:
            peer = cleanup.enter_context(socket.socket(socket.AF_UNIX))
            peer.settimeout(5)
            peer.connect(str(BUILD / f"{name}.peer.sock"))
            peers.append(peer)
        exchange()
        if reload:
            # Keep the same idle link. The first commit reaches an unowned
            # store. The second must go back through the first live owner.
            exchange(writer=0)
            log = console(instances[1])
            if not re.search(r"pulled 1000 entries .*?, root ", log):
                raise RuntimeError(log[-3000:])
            exchange(writer=1)
            log = console(instances[1])
            if "boot 3: 1000 entries written, 4020 in the tree" not in log:
                raise RuntimeError(log[-3000:])
            check_owner(console(instances[0]), 1000, 4020)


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
                link(names, cut, reload=interrupt and not cut)
                if cut:
                    continue
                rows = 1010 if interrupt else 1000 if boot % 2 else 10
                roots = set()
                for name in names:
                    log = console(name)
                    if "fault:" in log or "FAILED" in log:
                        raise RuntimeError(log[-3000:])
                    if boot <= 2:
                        direct = re.search(rf"pulled {rows} entries .*?, root ([0-9a-f]+)", log)
                        if not direct:
                            raise RuntimeError(log[-3000:])
                        roots.add(direct[1])
                    else:
                        check_owner(log, rows, 4020 if boot == 3 else 4040)
                    print(next(s for s in garden(name, "cells").splitlines() if s.startswith("cell 1:")))
                    for line in log.splitlines():
                        if line.startswith(("kvrbench:", "replicator: pulled")):
                            print(line)
                if len(roots) > 1:
                    raise RuntimeError(f"different root prefixes {roots}")


if __name__ == "__main__":
    run(True)
    run(False)
