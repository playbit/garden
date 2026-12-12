#!/usr/bin/env python3
"""Read the session clipboard before and after an offscreen compositor fault."""
from pathlib import Path
import re
import subprocess
import tempfile
import uuid

from recovery import BUILD, ROOT, build, cell_records, wait


def exercise(private, name):
    def cli(op, *words, capture=False):
        return subprocess.run([BUILD / "garden", op, "-n", name, *words], cwd=ROOT, check=True,
                              capture_output=capture, text=True, timeout=65)

    def key(code):
        cli("input", f"key {code} down", f"key {code} up")

    console = BUILD / (name + ".console")

    def marker(message, count=1):
        wait(lambda: console.exists() and console.read_text(errors="replace").count(message) >= count, message)

    comp = str(private.relative_to(ROOT) / "compositor.bin")
    cli("boot", "offscreen=1", "incognito=1", "service=0", "compositor=0", "gateway=1",
        "home=2", "clipboard=3", "gpu=4", comp, "_build/apps/gateway.g.bin",
        "_build/tests/clipboard.g.bin", "_build/apps/clipboard.g.bin", "_build/apps/gpu.g.bin")
    try:
        marker("clipboard-test: ready")
        wait(lambda: "Clipboard round trip" in cli("tree", capture=True).stdout, "client scene")
        cli("input", "move 40 40", "down left", "up left")
        key(38)  # L publishes eager text, empty bytes and a promise
        marker("clipboard-test: local published")
        key(19)  # R reads all three
        marker("clipboard-test: local eager and promise")
        # A separate headless provider exports the same fixture. Its
        # private channel to the service outlives both GUI incarnations.
        cli("load", "_build/tests/clipboard_provider.g.bin", "clipboard")
        marker("clipboard-provider: ready")
        key(19)
        marker("clipboard-provider: reads 1")
        marker("clipboard-test: local eager and promise", count=2)
        before = cell_records(name)
        service = next(k for k in before if k.endswith("/apps/clipboard.g.bin"))
        for command in ("pause", "stop"):
            denied = subprocess.run([BUILD / "garden", command, "-n", name, str(before[service][0])],
                                    cwd=ROOT, capture_output=True, text=True, timeout=10)
            assert denied.returncode != 0 and "role of the root" in denied.stderr, denied
        key(88)  # fault injected only into the test build of the compositor
        marker("replacement compositor presented its first frame")
        marker("clipboard-test: ready", count=2)
        wait(lambda: "Clipboard round trip" in cli("tree", capture=True).stdout, "restarted scene")
        cli("input", "move 40 40", "down left", "up left")
        key(19)
        marker("clipboard-provider: reads 2")
        marker("clipboard-test: local eager and promise", count=3)
        after = cell_records(name)
        client = next(k for k in before if k.endswith("/tests/clipboard.g.bin"))
        provider = next(k for k in before if k.endswith("/tests/clipboard_provider.g.bin"))
        assert before[service] == after[service] and before[provider] == after[provider]
        assert before[client] != after[client]
        cli("stop", "-w", "5", str(after[provider][0]))
        key(19)
        marker("clipboard-test: local eager and provider lost")
        cli("load", "_build/tests/clipboard_bulk.g.bin", "clipboard")
        marker("clipboard-bulk: published")
        cli("load", "_build/tests/clipboard_slow.g.bin", "clipboard")
        marker("clipboard-slow: waiting before enumeration")
        records = cell_records(name)
        slow = next(v[0] for k, v in records.items() if k.endswith("/clipboard_slow.g.bin"))
        cli("pause", str(slow))
        # A start replaces the cell at its label, so the second reader gets its own.
        pushed = cli("push", "_build/tests/clipboard_slow.g.bin", capture=True).stdout
        cli("start", re.search(r"garden: (\w+),", pushed).group(1), "second-reader", "clipboard")
        marker("clipboard-slow: all 32 formats and both byte streams matched")
        cli("resume", str(slow))
        marker("clipboard-slow: all 32 formats and both byte streams matched", count=2)
        records = cell_records(name)
        bulk_owner = next(v[0] for k, v in records.items() if k.endswith("/clipboard_bulk.g.bin"))
        cli("pause", str(bulk_owner))
        cli("load", "_build/tests/clipboard_replace.g.bin", "clipboard")
        marker("clipboard-replace: paused provider retired and replacement published")
        print("A paused reader resumed after a second reader completed the same 32-format "
              "manifest and 100001-byte eager and promised representations.")
        print(f"Local clipboard {after[service]} retained data across client restart "
              f"{before[client]} -> {after[client]}; provider {after[provider]} "
              "fulfilled another promise, then stopping it preserved eager and empty data.")
    finally:
        # Preserve a guest fault or assertion as the primary test failure.
        subprocess.run([BUILD / "garden", "halt", "-n", name], cwd=ROOT, timeout=65)
        (BUILD / (name + ".store.img")).unlink(missing_ok=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="local-clipboard-") as directory:
        private = Path(directory)
        build(private)
        exercise(private, "clip" + uuid.uuid4().hex[:7])
