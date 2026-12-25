#!/usr/bin/env python3
"""Follow a file from a second cell, abandon waits and fill the sessions."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("fs_local", ROOT / "tests/fs-local.py")
fs_local = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fs_local)


def main():
    with tempfile.TemporaryDirectory(dir=fs_local.BUILD) as path:
        disk = Path(path) / "wait.img"
        with disk.open("wb") as file:
            file.truncate(256 << 20)
        log = fs_local.boot(disk, "fsids=2-99", program="fs_wait")
        for marker in ("kept its pinned reader", "a rename and the deletion", "a wait followed an alias",
                       "abandoned waits returned their sessions", "one save woke"):
            assert marker in log, log[-5000:]
        subprocess.run([fs_local.BUILD / "storeverify", disk], check=True)
        for line in log.splitlines():
            if line.startswith("fs: "):
                print(line)


if __name__ == "__main__":
    main()
