#!/usr/bin/env python3
"""From a built Garden root, measure branches on disposable disks: branches.py [saves] [kinds]."""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "_build"
FORKS = 8  # OLD in branches.g
BOOTS = {0: 9, 1: 2 + 4 * FORKS, 2: 5}


def build(work, kind, saves):
    tree = work / f"src{kind}"
    shutil.copytree(ROOT / "src", tree)
    text = Path(__file__).with_suffix(".g").read_text()
    text = text.replace("const KIND int = 0", f"const KIND int = {kind}")
    (tree / "tests/branches.g").write_text(text.replace("const SAVES int = 64", f"const SAVES int = {saves}"))
    shutil.copyfile(ROOT / "tests/fixtures/fs-store/fs_prefix_fork.g", tree / "tests/fs_prefix_fork.g")
    source = work / "app.c"
    with source.open("wb") as out:
        subprocess.run([BUILD / "lang", "build", tree, "tests.branches.main"], stdout=out, check=True)
    subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env", source, work], cwd=ROOT, check=True)
    return (work / "app.bin").relative_to(ROOT)


def measure(work, kind, saves):
    binary = build(work, kind, saves)
    disk = work / "disk.img"
    with disk.open("wb") as file:
        file.truncate(256 << 20)
    for boot in range(BOOTS[kind]):
        log = subprocess.run(
            [BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
             f"console=hvc0 share=garden driver_async_probe=virtio-pci cellshare=2 -- /garden/{binary}",
             "2048", "4", f"share={ROOT}", f"disk={disk}"],
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=120).stdout
        assert "bedrock: cell 0: exit 0:" in log, log[-4000:]
        nodes, data, free = re.search(r"nodes in (\d+) pages, (\d+) pages of data.* (\d+) pages free;", log).groups()
        print(f"kind {kind} boot {boot} wrote {nodes} node and {data} data pages, {free} free")
        for line in re.findall(r"MEASURE (.*)", log):
            print("  ", line.strip(), flush=True)
    subprocess.run([BUILD / "storeverify", disk], check=True)


if __name__ == "__main__":
    saves = int(sys.argv[1]) if len(sys.argv) > 1 else 64
    for kind in map(int, sys.argv[2] if len(sys.argv) > 2 else "012"):
        with tempfile.TemporaryDirectory(dir=BUILD, prefix="branches-") as directory:
            measure(Path(directory), kind, saves)
