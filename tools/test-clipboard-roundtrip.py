#!/usr/bin/env python3
"""Round-trip two actual AppKit items through Garden's desktop clipboard client."""
import os
from pathlib import Path
import secrets
import subprocess
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
HELPER = BUILD / "test-clipboard-native"


def wait_for(path, message, count=1, timeout=25):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if path.exists() and path.read_text(errors="replace").count(message) >= count:
            return
        time.sleep(.05)
    raise RuntimeError(f"timed out waiting for {message} in {path}")


def main():
    subprocess.run(["gmake", "_build/test-clipboard-native", "_build/ClipboardTest.app.ok"], cwd=ROOT, check=True)
    board = str(uuid.uuid4())
    name = "clip" + secrets.token_hex(4)
    console = BUILD / (name + ".console")
    def keys(cmd, pid):
        subprocess.run([HELPER, cmd, board, str(pid)], check=True, timeout=10)

    def read(cmd):
        subprocess.run([HELPER, cmd, board], check=True, timeout=10)

    def native_source(log):
        with log.open("wb") as output:
            return subprocess.Popen([HELPER, "source", board], stdout=output)

    def garden(op, *args, check=True, capture=False):
        return subprocess.run([BUILD / "ClipboardTest.app/Contents/MacOS/garden", op, "-n", name, *args], cwd=ROOT, check=check,
                              timeout=60, capture_output=capture, text=True, env={**os.environ, "GARDEN_TEST_PASTEBOARD": board})

    with tempfile.TemporaryDirectory(prefix="garden-clipboard-") as private:
        log = Path(private) / "source"
        source = native_source(log)
        started = False
        try:
            wait_for(log, "ready")
            garden("boot", "incognito=1", "service=0", "compositor=0", "gateway=1",
                   "home=2", "gpu=3", "clipboard=4", "_build/apps/compositor.g.bin",
                   "_build/apps/gateway.bin", "_build/tests/clipboard.g.bin",
                   "_build/apps/gpu.bin", "_build/apps/clipboard.g.bin")
            started = True
            wait_for(console, "clipboard-test: ready")
            pid = int((BUILD / (name + ".pid")).read_text().strip())
            keys("focus", pid)
            until = time.monotonic() + 25
            while "Clipboard round trip" not in garden("tree", capture=True).stdout:
                if time.monotonic() >= until:
                    raise RuntimeError("clipboard client never drew its first scene")
                time.sleep(.1)
            garden("input", "move 40 40", "down left", "up left")
            # Only the injected shortcut arrives. The native provider sees no read.
            garden("input", "key 125 down", "key 47 down", "key 47 up", "key 125 up")
            wait_for(console, "clipboard-test: denied")
            assert log.read_text().splitlines() == ["ready"]
            keys("paste", pid)
            wait_for(console, "clipboard-test: selected second private")
            assert log.read_text().splitlines() == ["ready", "provided 1 0"]
            # Keep both offers live against this board generation. The guest
            # reads the older offer, releases it, then reads the newer one.
            keys("paste", pid)
            wait_for(console, "clipboard-test: independent native snapshots")
            assert log.read_text().splitlines() == ["ready", "provided 1 0"]
            read("blur")
            keys("enter", pid)
            wait_for(console, "clipboard-test: stale")
            assert log.read_text().splitlines() == ["ready", "provided 1 0"]
            keys("paste", pid)
            wait_for(console, "clipboard-test: selected second private", count=3)
            # Replace after enumeration. A request against the former
            # generation cannot reach either source's remaining promises.
            read("replace")
            keys("enter", pid)
            wait_for(console, "clipboard-test: stale", count=2)
            assert log.read_text().splitlines() == ["ready", "provided 1 0"]
            source.terminate()
            source.wait(timeout=10)
            source = native_source(log)
            wait_for(log, "ready")
            keys("paste", pid)
            wait_for(console, "clipboard-test: selected second private", count=4)
            assert log.read_text().splitlines() == ["ready", "provided 1 0"]
            keys("enter", pid)
            wait_for(console, "clipboard-test: published")
            assert log.read_text().splitlines() == ["ready", "provided 1 0", "provided 0 1"]
            read("list")
            marker = "clipboard-test: provided "
            assert marker not in console.read_text()
            read("second")
            wait_for(console, marker + "1 0")
            assert marker + "0 1" not in console.read_text()
            read("all")
            wait_for(console, marker + "0 1")
            callbacks = console.read_text(errors="replace")
            assert callbacks.count(marker + "1 0") == 1 and callbacks.count(marker + "0 1") == 1
            print("Garden ↔ macOS clipboard: selective native promises, ordered round-trip bytes: ok")
        finally:
            if started:
                garden("halt", check=False)
            (BUILD / (name + ".store.img")).unlink(missing_ok=True)
            read("release")
            source.terminate()
            source.wait(timeout=10)


if __name__ == "__main__":
    main()
