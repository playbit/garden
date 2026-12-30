#!/usr/bin/env python3
"""Exercise schema changes, commit failure and the slice-object header on a private disk."""
from contextlib import ExitStack
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

from desktop.recovery import program_output

root = Path(__file__).resolve().parents[1]
build = root / "_build"
full = "Alexandra Richardson de Oliveira, email alexandra@example.org, scores 6"

with tempfile.TemporaryDirectory(dir=build) as tmp:
    disk = Path(tmp) / "store.img"
    with disk.open("wb") as f:
        f.truncate(2 << 30)
    guest = Path(tmp) / "user.bin"
    cmdline = ("console=hvc0 share=garden driver_async_probe=virtio-pci"
               f" -- /garden/{guest.relative_to(root)}")
    command = [build / "vzrun", build / "linux/Image", build / "initramfs.cpio",
               cmdline, "2048", "4", f"share={root}", f"disk={disk}"]
    for binary, expected, fault in [
        ("slice_user_old.g", "", False),
        ("slice_user.g", "user 1: Alexandra Richardson, email , scores 5", False),
        ("slice_user_limit.g", "persist user: value and padded schema are 1048496 bytes", True),
        ("slice_user.g", f"user 2: {full}", False),
        ("slice_user_old.g", "", False),
        ("slice_user.g", f"user 3: {full}", False),
        ("slice_object.g", "replaced 20 name bytes and 20 score bytes", False),
        ("slice_object.g", "reopened Alexandra Richardson de Oliveira", False),
        ("slicerootprobe", "40 dead element bytes", False),
        ("slice_object_wide.g", "upgraded row: Alexandra Richardson de Oliveira, a new field", False),
        ("slice_object_wide.g", "upgraded row: Alexandra Richardson de Oliveira, a new field", False),
        ("slicerootprobe", "overlapping string extents", False),
        ("slice_object_wide.g", "persist rows: invalid stored slice extent or dead-byte count", True),
        ("slice_user.g", "persist user: its entry is not a value of its type", True),
    ]:
        shutil.copyfile(build / f"tests/{binary}.bin", guest)
        run = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             timeout=90)
        log = run.stdout.decode(errors="replace")
        result = "cell 0: fault: BRK" if fault else "cell 0: exit 0:"
        if run.returncode or result not in log or expected not in log:
            raise RuntimeError(log[-5000:])
        print(binary, expected or "committed", flush=True)

# Give each Garden its own initial table. Only the sender's second start
# writes the replacement name and sixth score. The recipient's next start
# must see both through its replicator.
def garden(*args):
    run = subprocess.run([build / "garden", *args], cwd=root, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT, text=True, timeout=90)
    if run.returncode:
        raise RuntimeError(run.stdout)
    return run.stdout


def stop_peer(instance):
    try:
        garden("halt", "-n", instance)
    except (RuntimeError, subprocess.TimeoutExpired) as error:
        raise RuntimeError(f"Could not confirm {instance} halted. Its store, console and "
                           f"control files are in {build} for recovery.") from error
    for suffix in (".pid", ".console", ".sock", ".peer.sock", ".store.img"):
        (build / (instance + suffix)).unlink(missing_ok=True)


def replicate():
    app = "_build/tests/slice_user.g.bin"
    with ExitStack() as cleanup:
        instances = []
        for _ in range(2):
            with tempfile.NamedTemporaryFile(dir=build, prefix="s", suffix=".store.img",
                                             delete=False) as store:
                store.truncate(2 << 30)
                instance = Path(store.name).name.removesuffix(".store.img")
            instances.append(instance)
            # Boot can fail after launching the VM. Attempt HALT in either case.
            cleanup.callback(stop_peer, instance)
            garden("boot", "-n", instance, "offscreen=1", "service=0", "gateway=0", "replicator=1",
                   "_build/apps/gateway.g.bin", "_build/apps/replicator.g.bin", app)
            deadline = time.monotonic() + 10
            while "is a tree" not in garden("console", "-n", instance, "-l", "60"):
                if time.monotonic() >= deadline:
                    raise RuntimeError(f"{instance}: initial tree was not discovered")
                time.sleep(.05)
        recipient, sender = instances
        garden("load", "-n", sender, "-w", "5", app)
        print(garden("link", "-w", "3", sender, recipient).strip(), flush=True)
        console = build / (recipient + ".console")
        start = console.stat().st_size
        garden("load", "-n", recipient, "-w", "5", app)
        log = program_output(console, start, "/garden/" + app)
        expected = "user 2: " + full
        if expected not in log or ": fault:" in console.read_text(errors="replace"):
            raise RuntimeError(console.read_text(errors="replace")[-8000:])
        print("recipient:", expected, flush=True)


replicate()
