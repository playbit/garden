#!/usr/bin/env python3
"""Run both link representations against fresh stores, including cold reopens."""
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"


def run(tree, out, variant):
    out.mkdir()
    source = out / "client.c"
    with source.open("wb") as generated:
        subprocess.run([BUILD / "lang", "build", tree, f"tests.branch_identity.{variant}"],
                       stdout=generated, check=True)
    subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env", source, out],
                   cwd=ROOT, check=True)
    disk = out / "disk"
    with disk.open("xb") as f:
        f.truncate(512 << 20)
    binary = (out / "app.bin").relative_to(ROOT)
    line = f"console=hvc0 driver_async_probe=virtio-pci share=garden cellshare=1 -- /garden/{binary}"
    for stage in range(4):
        vm = subprocess.run([BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
                             line, "4096", "4", f"share={ROOT}", f"disk={disk}"],
                            cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, timeout=120)
        log = vm.stdout
        if (vm.returncode or "bedrock: cell 0: exit 0:" not in log or
                f"identity: passed {stage}" not in log or ": fault:" in log):
            raise RuntimeError(log[-5000:])
        print(variant, *[s for s in log.splitlines() if s.startswith("identity:")], sep="\n", flush=True)
        subprocess.run([BUILD / "storeverify", disk], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="identity-") as tmp:
        tree = Path(tmp) / "src"
        shutil.copytree(ROOT / "src", tree)
        shutil.copyfile(ROOT / "tests/fixtures/branch_identity.g", tree / "tests/branch_identity.g")
        shutil.copyfile(ROOT / "tests/fixtures/fs-store/fs_prefix_fork.g", tree / "tests/fs_prefix_fork.g")
        for variant in ("explicit", "named"):
            run(tree, Path(tmp) / variant, variant)
