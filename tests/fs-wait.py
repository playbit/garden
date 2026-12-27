#!/usr/bin/env python3
"""Follow a file from a second cell, abandon waits and fill the sessions."""
import importlib.util
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("fs_local", ROOT / "tests/fs-local.py")
fs_local = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fs_local)
SESSIONS = int(re.search(r"^const SESSIONS int = (\d+)$", (ROOT / "src/sys/fs.g").read_text(), re.M)[1])


def check_stacks(program):
    """Every session and worker must find its data stacks: a miss ends the service."""
    report = subprocess.check_output([fs_local.BUILD / "lang", "check", ROOT / "src", program], text=True)
    needs = {name: int(need) for name, need in
             re.findall(r"^suspends fn sys\.fs\.(\S+) need (\d+)$", report, re.M)}
    # A pager takes a session's place, so it must need no more than one.
    assert needs["shared.pages"] <= needs["serve"]
    total = int(re.search(r"^stacks (\d+)$", report, re.M)[1]) + sum(needs.values()) \
        + (SESSIONS - 1) * needs["serve"]
    assert total <= 64, (program, total)
    print(f"{program}: {total} of 64 data stacks with {SESSIONS} sessions")


def check_records():
    """The service must live through a burst that fills its channel records."""
    binary = fs_local.BUILD / "tests/fs_records.g.bin"
    service = fs_local.BUILD / "tests/fs_records/service.g.bin"
    selection = subprocess.check_output(
        ["python3", "tools/selection.py", "0", binary.relative_to(ROOT), "--bind",
         f"tests.fs_records.service.main={service.relative_to(ROOT)}"], cwd=ROOT, text=True).strip()
    with tempfile.TemporaryDirectory(dir=fs_local.BUILD) as path:
        # How much arrives in one turn varies, so boot more than once.
        for n in range(3):
            disk = Path(path) / f"records{n}.img"
            with disk.open("wb") as file:
                file.truncate(256 << 20)
            log = subprocess.run(
                [fs_local.BUILD / "vzrun", fs_local.BUILD / "linux/Image", fs_local.BUILD / "initramfs.cpio",
                 "console=hvc0 share=garden driver_async_probe=virtio-pci "
                 f"{selection} -- /garden/{binary.relative_to(ROOT)}", "2048", "4", f"share={ROOT}", f"disk={disk}"],
                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=60).stdout
            assert "two attachments refused" in log and not re.search(r"cell \d+: fault:", log), log[-5000:]
    print(f"fs: {SESSIONS} sessions, every fault and two attachments at once left the service running")


def main():
    for program in ("sys.fs.main", "sys.fs.peer.main"):
        check_stacks(program)
    if sys.argv[1:] != ["--measure"]:
        check_records()
    with tempfile.TemporaryDirectory(dir=fs_local.BUILD) as path:
        disk = Path(path) / "wait.img"
        with disk.open("wb") as file:
            file.truncate(256 << 20)
        if sys.argv[1:] == ["--measure"]:
            try:
                log = fs_local.boot(disk, "fsids=2-99", program="fs_wait_bench")
            except RuntimeError as error:
                log = str(error)
            assert f"{SESSIONS - 1} waits asleep" in log and "bedrock: deadlock: every live cell is waiting" in log, log
            print("\n".join(line for line in log.splitlines() if line.startswith("fs_wait_bench: ")))
            print(f"fs: Bedrock found no message or timer due with {SESSIONS - 1} waits asleep")
            return
        log = fs_local.boot(disk, "fsids=2-99", program="fs_wait")
        for marker in ("kept its pinned reader", "a rename and the deletion", "a wait followed an alias",
                       "a folder's wait compared files and names",
                       "a folder's wait ended when an alias led elsewhere",
                       "abandoned waits returned their sessions", "one save woke"):
            assert marker in log, log[-5000:]
        subprocess.run([fs_local.BUILD / "storeverify", disk], check=True)
        for line in log.splitlines():
            if line.startswith("fs: "):
                print(line)


if __name__ == "__main__":
    main()
