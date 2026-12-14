#!/usr/bin/env python3
"""Check KV block reuse and physical page reclamation and retry a refused write preparation on a nearly full disk."""
import argparse
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
build = root / "_build"


def boot(program, disk, memory=2048, replicator=False, share=root):
    role = " first=1 replicator=0" if replicator else ""
    init = " /garden/_build/apps/init.bin" if replicator else ""
    peer = [f"peer={disk.parent}/peer.sock"] if replicator else []
    cmdline = ("console=hvc0 share=garden driver_async_probe=virtio-pci"
               f"{role} -- /garden/_build/tests/{program}.bin{init}")
    run = subprocess.run([build / "vzrun", build / "linux/Image", build / "initramfs.cpio",
                          cmdline, str(memory), "4", f"share={share}", f"disk={disk}", *peer],
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=90)
    if run.returncode or "cell 0: exit 0:" not in run.stdout:
        raise RuntimeError(run.stdout[-5000:])
    return run.stdout


def check_compaction(disk, tight, legacy_share=None):
    phases = ["fill", "delete"]
    if tight:
        phases.extend(["retry", "reopen"])
    phases.extend(["interrupt", "compact", "recompact", "refill", "verify"])
    pages = {}
    reopened = {}
    for phase in phases:
        program = "commitroom" if phase in ("retry", "reopen") else "kvreclaim"
        if phase == "interrupt" and not tight and not legacy_share:
            refused = boot(program, disk, replicator=True)
            assert "kvreclaim: discard refused, old roots verified" in refused, refused
        old = legacy_share and phase in ("fill", "delete", "interrupt", "compact")
        console = boot(program, disk, share=legacy_share if old else root)
        report = subprocess.check_output([build / "storeverify", disk], text=True).strip()
        pages[phase] = int(re.search(r"(\d+) pages free$", report)[1])
        if program == "kvreclaim":
            reopened[phase] = int(re.search(r"kvreclaim: reopened free blocks (\d+)", console)[1])
        else:
            assert "commitroom: ok" in console, console
        print(phase, *re.findall(rf"^{program}: (.*)$", console, re.MULTILINE), report, sep=" | ")
    before = pages["reopen" if tight else "delete"]
    if tight:  # Enough for the copies and metadata, too little for seven full writes.
        assert 2200 <= before < 2400, before
    assert reopened["interrupt"] == reopened["compact"] < reopened["refill"], reopened
    assert pages["interrupt"] == before, pages
    if legacy_share:
        assert pages["recompact"] >= pages["compact"] + 2048, pages
        assert reopened["recompact"] == reopened["refill"] > reopened["compact"], reopened
    else:
        assert pages["compact"] >= before + 2048, pages
    assert before < pages["refill"] < pages["recompact"] and pages["refill"] == pages["verify"], pages


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--legacy-guest", type=Path,
                    help="kvreclaim.bin linked to a pre-reclamation KV library")
args = parser.parse_args()

with tempfile.TemporaryDirectory(dir=build) as tmp:
    if args.legacy_guest:
        share = Path(tmp) / "legacy"
        binary = share / "_build/tests/kvreclaim.bin"
        binary.parent.mkdir(parents=True)
        shutil.copyfile(args.legacy_guest, binary)
        disk = Path(tmp) / "legacy.img"
        with disk.open("wb") as f:
            f.truncate(2048 << 20)
        check_compaction(disk, False, share)

    for size_mib in (2048, 256):
        disk = Path(tmp) / f"store-{size_mib}.img"
        with disk.open("wb") as f:
            f.truncate(size_mib << 20)
        check_compaction(disk, tight=size_mib == 256)

    disk = Path(tmp) / "records.img"
    with disk.open("wb") as f:
        f.truncate(256 << 20)
    for phase in ("retry", "reopen"):
        assert f"recordroom: {phase} ok" in boot("recordroom", disk)
    subprocess.run([build / "storeverify", disk], check=True)

    disk = Path(tmp) / "owner.img"
    with disk.open("wb") as f:
        f.truncate(256 << 20)
    assert "disk refusal preserved the root, retry committed" in boot("kvrowner", disk)
    subprocess.run([build / "storeverify", disk], check=True)

    disk = Path(tmp) / "discard.img"
    with disk.open("wb") as f:
        f.truncate(2048 << 20)
    assert "spacediscard: ok" in boot("spacediscard", disk)
    console = boot("kvbench", disk, memory=4096)
    assert "200 unrelated dirty blocks stayed uncommitted" in console
    print(*re.findall(r"^kvbench: (?:kv_compact|the compaction.s cell_commit with SYNC|of them free): .*$",
                      console, re.MULTILINE), sep="\n")
    subprocess.run([build / "storeverify", disk], check=True)
    assert "spacediscard: replicator refused" in boot("spacediscard", disk, replicator=True)
