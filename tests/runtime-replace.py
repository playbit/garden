#!/usr/bin/env python3
"""Change one live label's runtime in a disposable instance, after gmake."""
from hashlib import sha256
from pathlib import Path
import shutil
import subprocess
import tempfile
import uuid

from desktop.recovery import cell_records, wait

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"


def exercise(tmp):
    name = "runtime" + uuid.uuid4().hex[:8]
    console = BUILD / (name + ".console")

    def garden(op, *args, ok=True):
        cmd = [BUILD / "garden", op, "-n", name, *args]
        r = subprocess.run(cmd, cwd=ROOT, text=True, capture_output=True, timeout=60)
        reply = r.stdout + r.stderr
        assert (r.returncode == 0) == ok, (cmd, reply)
        return reply

    def pair(app, source):
        out = subprocess.check_output(["gmake", "-s", "runtime-app", "APP=" + app,
                                       "RUNTIME_SRC=" + str(source)], cwd=ROOT, text=True)
        d = ROOT / out.splitlines()[-1]
        assert d.parent == BUILD and d.name.startswith("runtime-app.")
        binary = (d / "app.bin").read_bytes()
        runtime = (d / "runtime.bin").read_bytes()
        shutil.rmtree(d)
        assert binary[24:56] == sha256(runtime).digest()
        return binary, runtime

    def push(data):
        path = tmp / "upload.bin"
        path.write_bytes(data)
        digest = sha256(data).hexdigest()
        assert digest in garden("push", path)
        return digest

    def observe(result):
        start = console.stat().st_size

        def seen():
            text = console.read_bytes()[start:]
            assert b"runtime fixed 7" not in text
            return (text.count(b"runtime fixed 1") >= 2 and
                    text.count(f"runtime watch {result}".encode()) >= 2)

        wait(seen, f"witness 1 and restarted cell {result}")
        cells = cell_records(name)
        print("memcmp", 1, result, cells, flush=True)
        return cells

    src = ROOT / "cell/runtime/mem.c"
    changed = tmp / "seven.c"
    # Both comparisons obey the C contract. Only the positive result differs.
    # The linker also accepts byte-sized read-only constants after .text.
    changed.write_text(src.read_text().replace("? -1 : 1;", "? -1 : 7;") +
                       "\nstatic const char tail __attribute__((used)) = 7;\n")
    probe = "tests/fixtures/runtime-watch.c"
    a, boot = pair(probe, src)
    b, other = pair(probe, changed)
    assert boot != other and (len(other) - 67) % 4 == 1
    try:
        garden("boot", "offscreen=1", "service=0", "network=0", "buildport=0",
               "incognito=1", "gateway=0", "_build/apps/gateway.g.bin")
        first = push(a)
        garden("start", first, "witness", "discard")
        garden("start", first, "edit")
        before = observe(1)

        def refuse(digest):
            out = garden("start", digest, "edit", ok=False)
            assert "the start was refused: -1" in out, out
            assert cell_records(name) == before

        second = push(b)
        refuse(second)  # Missing dependency.
        # Rehash both layers. Test the export address and ISA checks
        # independently of the digest check.
        for offset, field in [(29, bytes(8)), (18, b"\xff" * 4)]:
            bad = bytearray(other)
            bad[offset:offset + len(field)] = field
            broken = bytearray(b)
            broken[24:56] = bytes.fromhex(push(bad))
            refuse(push(broken))
        runtime_id = push(other)
        garden("start", second, "edit")
        after = observe(7)
        assert after["edit"] != before["edit"]
        for label in before.keys() - {"edit"}:
            assert after[label] == before[label]
        garden("collect")
        assert runtime_id in garden("binaries")
        garden("start", second, "peer")
        peer = observe(7)["peer"]
        garden("start", first, "edit")
        restored = observe(1)
        assert restored["edit"] != after["edit"] and restored["peer"] == peer
        assert observe(7)["peer"] == peer
        garden("stop", "-w", "5", str(peer[0]))
        garden("collect")
        assert runtime_id not in garden("binaries")
        push(other)
        for app in ["tests/runtime.c", "tests.hello.main"]:
            binary, runtime = pair(app, changed)
            assert runtime == other
            out = garden("start", "-w", "30", push(binary), "check")
            assert "exited with 0" in out, out
        final = observe(1)
        for label in before.keys() - {"edit"}:
            assert final[label] == before[label]
        print("restored the boot runtime, witness uninterrupted")
    finally:
        garden("halt")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=BUILD) as directory:
        exercise(Path(directory))
