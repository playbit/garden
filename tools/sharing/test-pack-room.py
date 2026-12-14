#!/usr/bin/env python3
"""Cross two direct Source packs with both peer readers stopped after WANT."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
import importlib
from pathlib import Path
import socket
import tempfile
import threading
import time
import uuid

pong = importlib.import_module("test-pong")


def publish(name, letter):
    # Distinct definitions on each side, enough to fill the native transport,
    # Bedrock's ring and more than one block of deferred output.
    with tempfile.TemporaryDirectory(dir=pong.BUILD) as tmp:
        tree = Path(tmp) / "src"
        tree.mkdir()
        body = "".join(f"  let _ = part{i} ()\n" for i in range(288))
        parts = "".join(f"\n-- {letter * 16384}\nfn part{i} -> int = {i}\n" for i in range(288))
        (tree / f"{letter}.g").write_text("fn main = {\n" + body + "}\n" + parts)
        pong.src(name, "import", str(tree))
    root = pong.src(name, "hash", "main", f"{letter}.main").split()[0]
    pong.src(name, "publish", root)
    return root


def relay(source, dest, both):
    pending = bytearray()
    total = 0
    while True:
        try:
            data = source.recv(65536)
        except TimeoutError as error:
            raise AssertionError(f"no END after {total} PACK bytes") from error
        assert data, "peer closed before END"
        pending.extend(data)
        while 0xc0 in pending:
            end = pending.index(0xc0)
            wire = bytes(pending[:end + 1])
            del pending[:end + 1]
            if len(wire) == 1:
                continue
            frame = wire[:-1].replace(b"\xdb\xdc", b"\xc0").replace(b"\xdb\xdd", b"\xdb")
            kind = frame[3]
            if kind == 3:  # Neither publisher can get ahead of the other.
                both.wait()
            dest.sendall(b"\xc0" + wire)
            if kind == 3:
                both.wait()
                time.sleep(1)
            elif kind == 4:
                total += len(frame) - 12
            elif kind == 5:
                assert total > 4 << 20, total
                return total


def main():
    with ExitStack() as cleanup:
        peers = []
        names = []
        roots = []
        for letter in ("a", "b"):
            name = "pack" + uuid.uuid4().hex[:7]
            names.append(name)
            cleanup.callback((pong.BUILD / (name + ".store.img")).unlink, missing_ok=True)
            pong.garden("boot", name, "offscreen=1", "network=0", "service=0", "gateway=0",
                        "source=1", "peer=1", "_build/apps/gateway.g.bin", "_build/apps/source.bin")
            cleanup.callback(pong.garden, "halt", name)
            roots.append(publish(name, letter))
            peer = cleanup.enter_context(socket.socket(socket.AF_UNIX))
            peer.settimeout(20)
            peer.connect(str(pong.BUILD / (name + ".peer.sock")))
            peers.append(peer)
        for name, root in zip(names, reversed(roots)):
            state = pong.src(name, "add", root)
            assert state == "fetching", state
        both = threading.Barrier(2, timeout=20)
        with ThreadPoolExecutor(2) as pool:
            jobs = [pool.submit(relay, peers[i], peers[1 - i], both) for i in range(2)]
            print("PACK bytes delivered", [job.result() for job in jobs])
        for name, root in zip(names, reversed(roots)):
            deadline = time.monotonic() + 30
            while True:
                status = pong.src(name, "status", root)
                if status.startswith("installed "):
                    print(name, status)
                    break
                assert status.startswith("fetching ") and time.monotonic() < deadline, status
                time.sleep(.05)


if __name__ == "__main__":
    main()
