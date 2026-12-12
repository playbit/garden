#!/usr/bin/env python3
"""Exercise a desktop-sized G4 closure on two offline Garden instances."""
from hashlib import sha256
import importlib
from pathlib import Path
import shutil
import tempfile
import time
import uuid

pong = importlib.import_module("test-pong")
garden, src, build = pong.garden, pong.src, pong.BUILD
roles = "home gpu clipboard fs ui_gallery ap quic vault compositor".split()


def desktop(tree):
    shutil.copytree(pong.REPO / "src", tree, ignore=shutil.ignore_patterns("tests", "c", ".base"))
    # Reach real programs through prog. Add enough distinct source to cross
    # both 10,265 objects and 4 MiB without requiring the LLM's model.
    bedrock = sha256((build / "bedrock").read_bytes()).hexdigest()
    root = f'fn main = {{\n  bedrock "{bedrock}"\n  let ready, _ = endpoint int\n'
    root += "".join(f"  let _ = prog sys.{role}.main\n" for role in roles)
    root += "".join(f"  let _ = part{i} ()\n" for i in range(512))
    root += "  try send ready 1\n}\n"
    root += "".join(f"\n-- {'x' * 1100}\nfn part{i} -> int = {i}\n" for i in range(512))
    (tree / "system.g").write_text(root)


def progress(b, root, state):
    deadline = time.monotonic() + 90
    while time.monotonic() < deadline:
        line = src(b, "status", root)
        fields = line.split()
        if fields[0] == state and int(fields[1]):
            print(line, flush=True)
            return int(fields[1]), int(fields[3])
        assert fields[0] == "fetching", line
        time.sleep(.1)
    raise RuntimeError(line)


def main():
    tag = uuid.uuid4().hex[:7]
    a, b = "da" + tag, "db" + tag
    live = set()

    def boot(n, online=True):
        fs = "_build/installed-blobs/fs.g.bin" if online else "_build/apps/fs.g.bin"
        live.add(n)
        garden("boot", n, "offscreen=1", "network=0", "service=0", "gateway=0", "source=1", "fs=2",
               *(["peer=1"] if online else []), "_build/apps/gateway.g.bin", "_build/apps/source.bin", fs)

    def stop():
        for n in list(live):
            garden("halt", n)
            live.remove(n)

    def fetch(root):
        with pong.link(a, b):
            assert src(b, "add", root) == "fetching"
            return progress(b, root, "installed")

    try:
        boot(a)
        boot(b)
        with tempfile.TemporaryDirectory(dir=build) as tmp:
            tree = Path(tmp) / "src"
            desktop(tree)
            src(a, "import", str(tree))
        names = ["sys.ui_gallery.main", "sys.home.main", "system.main"]
        roots = [src(a, "hash", "main", name).split()[0] for name in names]
        gallery, home, system = roots
        for root in roots:
            src(a, "publish", root)
        pong.cut_transfer(a, b, gallery, "cut" + tag)
        first, _ = progress(b, gallery, "fetching")
        assert src(b, "collect") == "0 cached objects collected"
        stop()
        boot(a)
        boot(b)
        rest, _ = fetch(gallery)
        src(b, "drop", gallery)
        assert src(b, "collect") == f"{first + rest} cached objects collected"

        # Home and Gallery are subsets of system. Count each object once.
        totals = [fetch(root) for root in (home, gallery, system)]
        count, size = map(sum, zip(*totals))
        print(f"Desktop: {count} objects, {size} encoded bytes", flush=True)
        assert count >= 10265 and size > 4 << 20
        stop()
        boot(b, online=False)
        assert src(b, "collect") == "0 cached objects collected"
        for name, root in zip(names, roots):
            src(b, "drop", root)
            assert src(b, "add", root) == "installed locally"
            result = garden("build", b, root).stdout
            print(result, flush=True)
            assert name in result and root in result
        for root, (number, _) in zip((system, gallery, home), reversed(totals)):
            src(b, "drop", root)
            assert src(b, "collect") == f"{number} cached objects collected"
    finally:
        stop()
        for n in (a, b):
            (build / (n + ".store.img")).unlink(missing_ok=True)


if __name__ == "__main__":
    main()
