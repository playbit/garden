#!/usr/bin/env python3
"""Ask one pinned revision of a project for single paths, as a preparation
would, and check what it answers across saves, branches and a power off."""
from importlib import import_module
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
FIXTURES = ROOT / "tests/fixtures"
PROJECT = "fsids=project:" + "5c" * 16 + ":branches"


def build(tree, *names, **others):
    """The fixtures with the sources they use, in a tree of their own."""
    shutil.rmtree(tree, ignore_errors=True)
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
    for path in (*(FIXTURES / "pinned").glob("*.g"), FIXTURES / "fs-store/fs_project_branches.g", FIXTURES / "fs-store/fs_branch_merge.g"):
        shutil.copyfile(path, tree / "tests" / path.name)
    subprocess.run([sys.executable, "-B", "tools/programs.py", "--tree", tree, *(f"{root}=tests/{n}.g.bin" for root, n in [(f"tests.{n}.main", n) for n in names] + list(others.items()))],
                   cwd=ROOT, check=True)


def rules():
    local = import_module("fs-local")
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="pinned-") as temp:
        disk = Path(temp) / "garden.img"
        with disk.open("wb") as out:
            out.truncate(256 << 20)
        chains = []
        for words, last in ((PROJECT + ":2-99999", "first boot done"), (PROJECT, "second boot done")):
            log = local.boot(disk, words, program="pinned_rules", timeout=119)
            print("\n".join(line for line in log.splitlines() if line.startswith("pinned:")))
            assert "pinned: " + last in log, log[-6000:]
            chains += re.findall(r"pinned: (?:first|again|restarted) (\w+) answered (\w+)", log)
        assert len(chains) == 3 and len(set(chains)) == 1, chains
        subprocess.run([BUILD / "storeverify", disk], check=True)


def main():
    with tempfile.TemporaryDirectory(prefix="pinned-src-") as temp:
        build(Path(temp) / "src", "pinned_rules")
    rules()


if __name__ == "__main__":
    main()
