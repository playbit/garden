#!/usr/bin/env python3
"""Recover two membership delivery orders and a withdrawal on Garden disks."""
from functools import partial
import importlib.util
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
spec = importlib.util.spec_from_file_location("fs_local", ROOT / "tests/fs-local.py")
fs_local = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fs_local)


def boot_disk(disk, phase, marker, *, service, cut=False):
    until = time.monotonic() + 10
    while True:
        try:
            log = fs_local.boot(disk, f"fsids={phase}-{phase}", program="fs_epoch_read",
                                service=service, cut=marker if cut else None)
            break
        except RuntimeError as error:
            if "storage device attachment is invalid" not in str(error) or time.monotonic() >= until:
                raise
            time.sleep(.1)
    assert marker in log, log[-5000:]
    subprocess.run([BUILD / "storeverify", disk], check=True, stdout=subprocess.DEVNULL)
    print("\n".join(line for line in log.splitlines() if line.startswith("epoch:")), flush=True)
    return log


def build_owner(tree, out):
    out.mkdir()
    generated = out / "owner.c"
    with generated.open("wb") as output:
        subprocess.run([BUILD / "lang", "build", tree, "tests.fs_epoch_mount.main"],
                       stdout=output, check=True)
    subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env", generated, out],
                   cwd=ROOT, check=True)
    return "/garden/" + (out / "app.bin").relative_to(ROOT).as_posix()


def add_power_cuts(tree):
    path = tree / "sys/fs/epoch_archive.g"
    source = path.read_text()
    anchor = "  let committed = if sync then cache.finish (key slot) else cache.publish (key slot)"
    assert source.count(anchor) == 1
    path.write_text(source.replace(anchor, '''  if slot == 5 && nextid == 10 then {
    print "epoch: staged B1 before publication\\n"
    tests.blobs.stop ()
  }
''' + anchor + '''
  if slot == 5 && nextid == 21 && committed > 0 then {
    print "epoch: durable close before acknowledgment\\n"
    tests.blobs.stop ()
  }'''))


def main():
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="fsepoch-") as temp:
        tmp = Path(temp)
        tree = tmp / "src"
        shutil.copytree(ROOT / "src", tree)
        shutil.copyfile(ROOT / "tests/fixtures/fs_epoch_mount.g", tree / "tests/fs_epoch_mount.g")
        boot = partial(boot_disk, service=build_owner(tree, tmp / "owner"))
        genesis = tmp / "genesis.img"
        with genesis.open("wb") as out:
            out.truncate(256 << 20)
        boot(genesis, 9, "epoch: genesis root")
        late, early, withdrawal = (tmp / f"{name}.img" for name in ("late", "early", "withdrawal"))
        for disk in (late, early, withdrawal):
            subprocess.run(["cp", "-c", genesis, disk], check=True)
        damaged = tmp / "damaged.img"
        subprocess.run(["cp", "-c", genesis, damaged], check=True)
        boot(damaged, 40, "epoch: installed unknown record version")
        boot(damaged, 41, "epoch: damaged archive refused", service="/apps/fs.g.bin")
        for phase in (50, 51):
            full = tmp / f"capacity-{phase}.img"
            subprocess.run(["cp", "-c", genesis, full], check=True)
            boot(full, phase, "epoch: missing member capacity reserved")
            boot(full, 52, "epoch: member consumed its reservation after reboot")
        queued = tmp / "queued.img"
        subprocess.run(["cp", "-c", genesis, queued], check=True)
        boot(queued, 53, "epoch: queued closes completed together")
        boot(queued, 54, "epoch: file 2 final", service="/apps/fs.g.bin")
        for variant, name in enumerate(("cycle", "birth-witness", "alias-parent", "fallback",
                                        "rank-one", "rank-three"), 1):
            disk = tmp / f"{name}.img"
            subprocess.run(["cp", "-c", genesis, disk], check=True)
            boot(disk, 60 + variant, f"epoch: refused successor {variant} at journal 3")
            boot(disk, 56, "epoch: predecessor completed at generation 2 journal 4")
            boot(disk, 57, "epoch: file 2 draft", service="/apps/fs.g.bin")
        for i, name in enumerate(("known-assignment", "missing-assignment")):
            disk = tmp / f"{name}.img"
            subprocess.run(["cp", "-c", genesis, disk], check=True)
            boot(disk, 70 + i, f"epoch: witness close at journal {4 + i}")
            for _ in range(2):
                boot(disk, 72 + i, f"epoch: preserved predecessor at generation 2 journal {5 + i}")
            boot(disk, 74, "epoch: damaged membership fenced" if i else "epoch: file 2 draft",
                 service="/apps/fs.g.bin")
        pending = tmp / "pending-successor.img"
        subprocess.run(["cp", "-c", genesis, pending], check=True)
        boot(pending, 75, "epoch: completed predecessor behind waiting successor")
        boot(pending, 74, "epoch: current view fenced", service="/apps/fs.g.bin")
        boot(pending, 76, "epoch: completed successor at generation 3")
        boot(pending, 74, "epoch: file 2 final", service="/apps/fs.g.bin")
        committed, proposed = (tmp / f"births-{name}.img" for name in ("committed", "proposed"))
        for disk in (committed, proposed):
            subprocess.run(["cp", "-c", genesis, disk], check=True)
        boot(committed, 80, "epoch: committed close waits for second birth")
        boot(committed, 74, "epoch: current view fenced", service="/apps/fs.g.bin")
        for _ in range(2):
            boot(committed, 81, "epoch: conflicting member retained at journal 5")
        boot(committed, 74, "epoch: damaged membership fenced", service="/apps/fs.g.bin")
        boot(proposed, 82, "epoch: conflicting close refused before commit")
        boot(proposed, 74, "epoch: file 2 draft", service="/apps/fs.g.bin")
        add_power_cuts(tree)
        cut_owner = build_owner(tree, tmp / "cut")
        before = boot(late, 10, "epoch: staged B1 before publication", service=cut_owner, cut=True)
        assert "epoch: refused malformed successor while waiting for B1" in before
        boot(late, 11, "epoch: recovered fenced generation 1 journal 4")
        boot(late, 11, "epoch: current view fenced", service="/apps/fs.g.bin")
        boot(late, 12, "epoch: recovered generation 2 journal 5")
        late_log = boot(late, 13, "epoch: recovered generation 2 journal 5")
        boot(early, 20, "epoch: file 2 field notes")
        boot(early, 21, "epoch: durable close before acknowledgment", service=cut_owner, cut=True)
        early_log = boot(early, 22, "epoch: recovered generation 4 journal 5")
        signature = r"epoch: file 2 final revision [0-9.]+"
        expected = re.search(signature, late_log)[0]
        assert re.search(signature, early_log)[0] == expected
        boot(early, 22, expected, service="/apps/fs.g.bin")
        boot(withdrawal, 30, "both stale opens and closes conflicted, fresh close published")
        boot(withdrawal, 31, "epoch: fresh close receipt recovered", service="/apps/fs.g.bin")


if __name__ == "__main__":
    main()
