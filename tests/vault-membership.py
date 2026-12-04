#!/usr/bin/env python3
"""Exercise filesystem membership and offline close recovery on disposable Garden stores."""
from pathlib import Path
import subprocess
import tempfile

BUILD = Path(__file__).resolve().parents[1] / "_build"
MARKERS = (
    "vaultmember: writer admitted and signed rotation staged",
    "vaultmember: recovered rotation and retained the reader roster",
    "vaultmember: replaced both device keys and received fresh historical wraps",
    "vaultmember: continuing reader imported and replayed its successor wrap",
    "vaultmember: reopened encrypted rosters offline and required a fresh session after signing back in",
    "vaultmember: Source acquired its configured grant after sign-in and renewed its retired session",
)


def run(driver, child, markers):
    with tempfile.TemporaryDirectory(prefix="garden-vault-membership-") as temporary:
        disk = Path(temporary) / "store.img"
        with disk.open("xb") as store:
            store.truncate(256 << 20)
        for marker in markers:
            # The writer and reader fixture shares one slot's budget with its
            # vault and the mounted archive that stages the withdrawn save.
            ram_mib = 2112 if driver == "vaultmember" else 2048
            result = subprocess.run([
                BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
                "console=hvc0 share=garden driver_async_probe=virtio-pci "
                f"prog0=/garden/tests/{child}.g.bin prog1=/garden/tests/fsmemberreplace.g.bin "
                "prog2=/garden/tests/fsmembersessions.g.bin prog3=/garden/tests/fsreaderrotation.g.bin "
                f"-- /garden/tests/{driver}.g.bin",
                str(ram_mib), "4", f"share={BUILD}", f"disk={disk}",
            ], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=90)
            if result.returncode or marker not in result.stdout or "sv: cell 0: exit 0:" not in result.stdout:
                raise RuntimeError(result.stdout)
            print(marker, flush=True)
            print(next(line for line in result.stdout.splitlines() if line.startswith("sv: cell 0: exit 0:")), flush=True)


if __name__ == "__main__":
    run("vaultmember", "fsmountmember", MARKERS)
    run("fsclosedgroups", "fsclosedgroups/receipt", (
        "fsclosedgroups: retained dependent groups and the signed close",
        "fsclosedgroups: recovered both signed groups in dependency order",
    ))
