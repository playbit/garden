#!/usr/bin/env python3
"""Follow a file from a second cell, abandon waits and fill the sessions."""
import importlib.util
from pathlib import Path
import subprocess
import sys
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
        if sys.argv[1:] == ["--measure"]:
            try:
                log = fs_local.boot(disk, "fsids=2-99", program="fs_wait_bench")
            except RuntimeError as error:
                log = str(error)
            assert "7 waits asleep" in log and "bedrock: deadlock: every live cell is waiting" in log, log
            print("\n".join(line for line in log.splitlines() if line.startswith("fs_wait_bench: ")))
            print("fs: Bedrock found no message or timer due with 7 waits asleep")
            return
        log = fs_local.boot(disk, "fsids=2-99", program="fs_wait")
        for marker in ("kept its pinned reader", "a rename and the deletion", "a wait followed an alias",
                       "abandoned waits returned their sessions", "one save woke", "gave way to new sessions"):
            assert marker in log, log[-5000:]
        subprocess.run([fs_local.BUILD / "storeverify", disk], check=True)
        for line in log.splitlines():
            if line.startswith("fs: "):
                print(line)


if __name__ == "__main__":
    main()
