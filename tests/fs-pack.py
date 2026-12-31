#!/usr/bin/env python3
"""Make a project of the size of Garden's own tree with packs, and open it again after a power off."""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).parent))
from importlib import import_module

BUILD = Path(__file__).resolve().parents[1] / "_build"
PROJECT = "fsids=project:" + "5b" * 16


def main():
    local = import_module("fs-local")
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="pack-") as temp:
        disk = Path(temp) / "garden.img"
        with disk.open("wb") as out:
            out.truncate(1 << 30)
        for words in (PROJECT + ":2-99999", PROJECT):
            log = local.boot(disk, words, program="fs_pack", timeout=119)
            lines = [line for line in log.splitlines() if line.startswith("fs_pack:") or "exit" in line]
            print("\n".join(lines))
            assert "fs_pack: done" in log, log[-6000:]
        subprocess.run([BUILD / "storeverify", disk], check=True)
        print(f"fs_pack: the store takes {disk.stat().st_blocks * 512} bytes")


if __name__ == "__main__":
    main()
