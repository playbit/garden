#!/usr/bin/env python3
"""Exercise the filesystem vault grant twice on one disposable Garden store."""
from pathlib import Path
import subprocess
import tempfile

BUILD = Path(__file__).resolve().parents[1] / "_build"
MARKERS = (
    "vaultmember: generated, signed, imported and isolated the membership keys",
    "vaultmember: reopened both compartments and used their private keys offline",
)


def main():
    with tempfile.TemporaryDirectory(prefix="garden-vault-membership-") as temporary:
        disk = Path(temporary) / "store.img"
        with disk.open("xb") as store:
            store.truncate(256 << 20)
        for marker in MARKERS:
            result = subprocess.run([
                BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
                "console=hvc0 share=garden driver_async_probe=virtio-pci -- /garden/tests/vaultmember.g.bin",
                "2048", "4", f"share={BUILD}", f"disk={disk}",
            ], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=90)
            if result.returncode or marker not in result.stdout or "sv: cell 0: exit 0:" not in result.stdout:
                raise RuntimeError(result.stdout)
            print(marker, flush=True)
            print(next(line for line in result.stdout.splitlines() if line.startswith("sv: cell 0: exit 0:")), flush=True)


if __name__ == "__main__":
    main()
