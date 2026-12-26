#!/usr/bin/env python3
"""Exercise filesystem membership and offline close recovery on disposable Garden stores."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
CHILDREN = ("fs_member_replace", "fs_member_sessions", "fs_reader_rotation")
MARKERS = (
    "vault_member: writer admitted and signed rotation staged",
    "vault_member: recovered rotation and retained the reader roster",
    "vault_member: replaced both device keys and received fresh historical wraps",
    "vault_member: continuing reader imported and replayed its successor wrap",
    "vault_member: reopened encrypted rosters offline and required a fresh session after signing back in",
)


def run(driver, child, markers):
    bindings = [word for name in (child, *CHILDREN) for word in
                ("--bind", f"tests.{name.replace('/', '.')}.main=_build/tests/{name}.g.bin")]
    selection = subprocess.check_output(["python3", "tools/selection.py", "0", f"_build/tests/{driver}.g.bin",
                                         *bindings], cwd=ROOT, text=True).strip()
    with tempfile.TemporaryDirectory(prefix="garden-vault-membership-") as temporary:
        disk = Path(temporary) / "store.img"
        with disk.open("xb") as store:
            store.truncate(256 << 20)
        for marker in markers:
            # The writer and reader fixture shares one slot's budget with its
            # vault and the mounted archive that stages the withdrawn save.
            ram_mib = 2112 if driver == "vault_member" else 2048
            result = subprocess.run([
                BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
                "console=hvc0 share=garden driver_async_probe=virtio-pci "
                f"{selection} -- /garden/_build/tests/{driver}.g.bin",
                str(ram_mib), "4", f"share={ROOT}", f"disk={disk}",
            ], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=90)
            if result.returncode or marker not in result.stdout or "bedrock: cell 0: exit 0:" not in result.stdout:
                raise RuntimeError(result.stdout)
            print(marker, flush=True)
            print(next(line for line in result.stdout.splitlines() if line.startswith("bedrock: cell 0: exit 0:")), flush=True)


if __name__ == "__main__":
    run("vault_member", "fs_mount_member", MARKERS)
    run("fs_closed_groups", "fs_closed_groups/receipt", (
        "fs_closed_groups: retained dependent groups and the signed close",
        "fs_closed_groups: recovered both signed groups in dependency order",
    ))
