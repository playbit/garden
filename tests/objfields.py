#!/usr/bin/env python3
"""Check field ownership and schema upgrades across restarts on two private disks."""
from pathlib import Path
import os
import selectors
import signal
import shutil
import subprocess
import tempfile
import time

root = Path(__file__).resolve().parents[1]
build = root / "_build"
programs = ["obj_fields"] * 4 + ["obj_field_split"] * 2 + ["obj_fields_wide"] * 2
messages = [
    "created two children",
    "staged replacement, waiting before document commit",
    "old child survived restart, committed replacement and move",
    "reopened replacement and moved child",
    "child already has a writable handle",
    "commit both documents of a move",
    "upgraded the document and edited its child",
    "reopened upgraded document and edited child",
]


def boot(args, expected, power_cut, refusal):
    marker = f"{'obj' if refusal else 'obj_fields'}: {expected}".encode()
    if not power_cut:
        run = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
        cell_exit = f"cell 0: exit {int(refusal)}:".encode()
        if run.returncode or marker not in run.stdout or cell_exit not in run.stdout:
            raise RuntimeError(run.stdout[-5000:].decode(errors="replace"))
        return
    # The marker follows either staging or synchronous COMMIT in the G program.
    # Cut power before normal handle drops and the shutdown flush.
    log = bytearray()
    deadline = time.monotonic() + 90
    with subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as runner:
        try:
            with selectors.DefaultSelector() as ready:
                ready.register(runner.stdout, selectors.EVENT_READ)
                while marker not in log:
                    if not ready.select(max(0, deadline - time.monotonic())):
                        raise TimeoutError(expected)
                    chunk = os.read(runner.stdout.fileno(), 8192)
                    if not chunk:
                        raise RuntimeError(log[-5000:].decode(errors="replace"))
                    log.extend(chunk)
            runner.kill()
            assert runner.wait(timeout=10) == -signal.SIGKILL
        finally:
            if runner.poll() is None:
                runner.kill()


def check(image):
    with tempfile.TemporaryDirectory(dir=build) as tmp:
        restart(Path(tmp), image)


def restart(tmp, image):
    disk = Path(tmp) / "store.img"
    with disk.open("wb") as f:
        f.truncate(2 << 30)
    guest = Path(tmp) / "document.bin"
    snapshots = []
    for index, (program, expected) in enumerate(zip(programs, messages)):
        shutil.copyfile(image(program, index), guest)
        cmdline = ("console=hvc0 share=garden driver_async_probe=virtio-pci"
                   f" -- /garden/{guest.relative_to(root)}")
        boot([build / "vzrun", build / "linux/Image", build / "initramfs.cpio",
              cmdline, "2048", "4", f"share={root}", f"disk={disk}"], expected, index in (1, 2),
             program == "obj_field_split")
        report = subprocess.check_output([build / "storeverify", disk, "--cell-ids"], text=True)
        ids = {line.split()[-1] for line in report.splitlines() if line.startswith("cell object ")}
        assert len(ids) == (3 if program == "obj_fields_wide" else 2), report
        snapshots.append(ids)
        print(expected, sorted(ids), flush=True)
    original, staged, replaced, reopened, busy, refused, upgraded, edited = snapshots
    assert original == staged
    assert len(original - replaced) == len(replaced - original) == 1
    assert replaced == reopened == busy == refused
    assert len(upgraded & reopened) == 1  # the text kept its id through the cover upgrade
    assert upgraded == edited

    # A separate table exercises the mapping budget with a variable-size root.
    run_disk = Path(tmp) / "runs.img"
    with run_disk.open("wb") as f:
        f.truncate(2 << 30)
    for index, expected in enumerate(("committed 34 growing children", "replaced growing child while its old handle was open")):
        shutil.copyfile(image("obj_field_runs", index), guest)
        boot([build / "vzrun", build / "linux/Image", build / "initramfs.cpio",
              cmdline, "2048", "4", f"share={root}", f"disk={run_disk}"], expected, False, False)
        subprocess.run([build / "storeverify", run_disk], check=True)
        print(expected, flush=True)


if __name__ == "__main__":
    check(lambda program, _: build / f"tests/{program}.g.bin")
