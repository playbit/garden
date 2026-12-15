#!/usr/bin/env python3
"""Run the two-store M13 acceptance from a built checkout on an Apple silicon Mac."""
import contextlib
import hashlib
import json
from pathlib import Path
import re
import selectors
import socket
import subprocess
import time
import uuid

REPO = Path(__file__).resolve().parents[2]
BUILD = REPO / "_build"
CLI = BUILD / "garden"
ROOTS = [line[22:] for line in (REPO / "lang/test/source-pack-v2.hex").read_text().splitlines()
         if line.startswith("> 0201")]


def garden(op, instance, *args, text=None, check=True):
    # Desktop builds by hash. Pong builds through run and garden_build.
    timeout = 180 if op in ("build", "run", "mcp") else 120
    r = subprocess.run([CLI, op, "-n", instance, *args], cwd=REPO, input=text,
                       capture_output=True, text=True, timeout=timeout)
    if check and r.returncode:
        raise RuntimeError(f"{op} {instance} {args}: {r.stdout}{r.stderr}")
    return r


def src(instance, op, *words, text=None):
    return garden("src", instance, op, *words, text=text).stdout.strip()


def status(instance, root, state, count, size, timeout=15):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        line = src(instance, "status", root)
        if line.startswith(f"{state} {count} objects {size} bytes "):
            return line
        time.sleep(.025)
    raise RuntimeError(f"{instance}: expected {state} {count}/{size}, last status {line}")


def check_pin_limit(instance, retained):
    # One installed Pong remains. Use a session so filling the other slots leaves main alone.
    src(instance, "open", "main", "limit")
    roots = []
    for i in range(16):
        src(instance, "put", "limit", "", text=f"fn sample = exit ({i})")
        root = src(instance, "hash", "limit", "sample").split()[0]
        roots.append(root)
        if i < 15:
            src(instance, "add", root)
    refused = garden("src", instance, "add", root, check=False)
    if not refused.returncode or "all 16 source pin slots are in use" not in refused.stderr:
        raise RuntimeError(f"expected local pin limit: {refused.stdout}{refused.stderr}")
    src(instance, "add", retained)  # An existing pin still fits.
    src(instance, "drop", roots[0])
    if src(instance, "add", root) != "installed locally":
        raise RuntimeError("could not use the freed pin slot offline")
    for root in roots[1:]:
        src(instance, "drop", root)
    src(instance, "abort", "limit")


@contextlib.contextmanager
def link(author, recipient, measure=False):
    with subprocess.Popen([CLI, "link", "-w", "2" if measure else "60", author, recipient], cwd=REPO,
                          stdout=subprocess.PIPE, text=True) as p:
        try:
            line = p.stdout.readline()
            if "are linked" not in line:
                raise RuntimeError(f"garden link failed: {line}")
            yield
            if measure:
                summary = p.communicate(timeout=5)[0].strip()
                if p.returncode or not summary:
                    raise RuntimeError("missing garden link wire counts")
                print(summary, flush=True)
        finally:
            p.terminate()
            p.wait(timeout=5)


def cut_transfer(author, recipient, root, relay):
    """Insert a byte tap after garden link only for the interrupted attempt."""
    path = BUILD / (relay + ".peer.sock")
    with socket.socket(socket.AF_UNIX) as listener, socket.socket(socket.AF_UNIX) as dest:
        listener.bind(str(path))
        listener.listen(1)
        try:
            dest.connect(str(BUILD / (recipient + ".peer.sock")))
            with link(author, relay), listener.accept()[0] as source, selectors.DefaultSelector() as sel:
                src(recipient, "add", root)
                sel.register(dest, selectors.EVENT_READ)
                sel.register(source, selectors.EVENT_READ)
                buffer = bytearray()
                packs = toward_author = toward_recipient = 0
                deadline = time.monotonic() + 10
                while time.monotonic() < deadline:
                    for key, _ in sel.select(1):
                        data = key.fileobj.recv(8192)
                        if not data:
                            raise RuntimeError("unexpected end of link")
                        if key.fileobj is dest:
                            toward_author += len(data)
                            source.sendall(data)
                            continue
                        buffer.extend(data)
                        while 0xc0 in buffer:
                            end = buffer.index(0xc0)
                            body = bytes(buffer[:end])
                            del buffer[:end+1]
                            plain = body.replace(b"\xdb\xdc", b"\xc0").replace(b"\xdb\xdd", b"\xdb")
                            if plain[2:4] == bytes([2, 4]):
                                packs += 1
                                if packs == 2:
                                    dest.sendall(body[:32])
                                    print(f"cut wire: {toward_recipient+32} bytes toward recipient, "
                                          f"{toward_author} bytes toward author", flush=True)
                                    return
                            toward_recipient += len(body) + 1
                            dest.sendall(body + b"\xc0")
                raise RuntimeError("timed out waiting for second pack")
        finally:
            path.unlink(missing_ok=True)


def author(a):
    src(a, "open", "main", "pong")
    input_fn = "fn handleinput -> int = { let e = sys.InputRecord { key = %d }\n return e.key }"
    for ns, definition in [
            ("sys", "type InputRecord = rec key int"),
            ("sys.wgpu", "fn createinstance -> int = 8"),
            ("app.pong.render", "fn frame -> int = sys.wgpu.createinstance ()"),
            ("app.pong", input_fn % 1),
            ("app.pong", "fn main = exit (render.frame () + handleinput ())"),
            ("app.pong", "fn unused -> int = 99")]:
        src(a, "put", "pong", ns, text=definition)
    first_commit = None
    for version, root in enumerate(ROOTS):
        if version:
            src(a, "put", "pong", "app.pong", text=input_fn % 2)
        commit = src(a, "commit", "pong", "Pong")
        if not version:
            first_commit = commit.splitlines()[-1]
        actual = src(a, "hash", "main", "app.pong.main").split()[0]
        if actual != root:
            raise RuntimeError(f"fixture root {root}, author computed {actual}")
        src(a, "publish", root)
    if src(a, "hash", first_commit, "app.pong.main").split()[0] != ROOTS[0]:
        raise RuntimeError("first authored commit no longer names the original")


def main():
    tag = uuid.uuid4().hex[:8]
    a, b, relay = [role + tag for role in ("pa", "pb", "cut")]
    live = []
    def boot(name, peer=True):
        args = ["offscreen=1", "service=0", "gateway=0", "source=1"]
        if peer:
            args.append("peer=1")
        live.append(name)
        garden("boot", name, *args, "_build/apps/gateway.g.bin", "_build/apps/source.bin")
    def halt(name):
        garden("halt", name)
        live.remove(name)
    def run(root, code):
        line = garden("run", b, "-w", "3", root).stdout
        if not re.search(rf"exited with {code}\b", line):
            raise RuntimeError(f"expected exit {code}: {line}")
        print(line.strip(), flush=True)
    try:
        boot(a)
        boot(b)
        src(b, "open", "main", "mine")
        src(b, "put", "mine", "", text="fn local -> int = 17")
        src(b, "commit", "mine", "Mine")
        before = src(b, "log", "main")
        author(a)
        named = garden("run", a, "-w", "3", "app.pong.main").stdout
        if not re.search(r"exited with 10\b", named):
            raise RuntimeError(f"author could not run Pong by name: {named}")
        old, new = ROOTS
        cut_transfer(a, b, old, relay)
        print("cut", status(b, old, "fetching", 4, 462), flush=True)
        if src(b, "collect") != "0 cached objects collected":
            raise RuntimeError("collection reclaimed a pending object")
        for phase, root, count, size in [("resume", old, 6, 314), ("cold", old, 10, 776),
                                         ("edit", new, 3, 355)]:
            if phase == "cold":
                src(b, "drop", old)
                if src(b, "collect") != "10 cached objects collected":
                    raise RuntimeError("cold cache setup failed")
            with link(a, b, measure=True):
                src(b, "add", root)
                print(phase, status(b, root, "installed", count, size), flush=True)
        halt(a)
        halt(b)
        boot(b, peer=False)
        request = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                   "params": {"name": "garden_build", "arguments": {"app": old}}}
        output = garden("mcp", b, "graph", text=json.dumps(request) + "\n").stdout
        reply = next(r for r in map(json.loads, output.splitlines()) if r.get("id") == 1)
        build = reply.get("result", {}).get("structuredContent", {})
        binary = build.get("binary")
        expected = BUILD / "pins" / old / "program.g.bin"
        if not binary or Path(binary).resolve() != expected or not build.get("bytes"):
            raise RuntimeError(f"graph-mode build by hash failed: {reply}")
        request["params"] = {"name": "garden_run", "arguments": {"program": old, "wait": 3}}
        output = garden("mcp", b, "graph", text=json.dumps(request) + "\n").stdout
        reply = next(r for r in map(json.loads, output.splitlines()) if r.get("id") == 1)
        started = reply["result"]["structuredContent"]
        assert started["label"] == "source-" + old and "binary" not in started, reply
        assert started["hash"] == hashlib.sha256(expected.read_bytes()).hexdigest(), reply
        run(old, 9)
        run(new, 10)
        src(b, "drop", old)
        result = src(b, "collect")
        if result != "3 cached objects collected":
            raise RuntimeError(result)
        print(result)
        if garden("run", b, old, check=False).returncode == 0:
            raise RuntimeError("removed root still launches")
        run(new, 10)
        if before != src(b, "log", "main"):
            raise RuntimeError("recipient main moved")
        print("Recipient main and author history verified.")
        check_pin_limit(b, new)
    finally:
        for name in reversed(live):
            garden("halt", name, check=False)
        # Keep the named stores for inspection; no preexisting instance was used.
        print("Stores:", BUILD / (a + ".store.img"), BUILD / (b + ".store.img"))


if __name__ == "__main__":
    main()
