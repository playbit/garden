"""Time builds by name, and the browsing after them, in two trees' images.

After gmake in both trees, from the repository root:
  tools/stored-names/host.sh (makes the source this imports)
  python3 tools/stored-names/bench.py CONTROL 3 tests.hello.main sketch.main sys.home.main > timings.txt
  python3 tools/stored-names/table.py timings.txt
CONTROL is a checkout of the commit this tree's prototype began at, with a
path short enough for a socket. Each program gets a boot of each image,
turn about, from a clone of one imported disk. Boots nothing at once.
"""
import hashlib
import re
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HERE = ROOT / "_build/stored-names"
KITS = {"tree": Path(sys.argv[1]).resolve(), "named": ROOT}
EDITS = {  # program: namespace, definition edited, old, new
    "tests.hello.main": ("tests.hello", "main", "hello from cell", "hello from sell"),
    "sketch.main": ("sketch", "main", "(ref d) false", "(ref d) true"),
    "sys.home.main": ("sys.home", "MENUGAP", "= 6", "= 7"),
}


class Boot:
    def __init__(self, kit, disk, mem="2048", name="c"):
        self.kit, self.name = KITS[kit], name + kit[0]
        self.socket = self.kit / "_build" / (self.name + ".sock")
        self.socket.unlink(missing_ok=True)
        self.log = HERE / f"boot-{name}-{kit}.log"
        line = ("console=hvc0 share=garden driver_async_probe=virtio-pci gateway=0 source=1 first=2 -- "
                "/garden/_build/apps/gateway.g.bin /garden/_build/apps/source.bin /garden/_build/apps/init.bin")
        self.out = self.log.open("ab")
        self.vm = subprocess.Popen(["_build/vzrun", "_build/linux/Image", "_build/initramfs.cpio", line, mem, "4",
                                    "share=.", f"disk={disk}", f"agent={self.socket}"],
                                   cwd=self.kit, stdout=self.out, stderr=subprocess.STDOUT)
        until = time.monotonic() + 40
        while not self.socket.exists() or self.run("ping").returncode:
            assert self.vm.poll() is None and time.monotonic() < until, self.log.read_text()[-3000:]
            time.sleep(.05)

    def run(self, op, *args, input=None):
        return subprocess.run(["_build/garden", op, "-n", self.name, *map(str, args)], cwd=self.kit,
                              capture_output=True, input=input, timeout=300)

    def src(self, *args, input=None, ok=True):
        at = time.monotonic()
        r = self.run("src", *args, input=input)
        ms = (time.monotonic() - at) * 1e3
        assert not ok or r.returncode == 0, (args, r.stderr)
        return ms, r

    def halt(self):
        self.run("halt")
        try:
            self.vm.wait(timeout=20)
        finally:
            self.close()

    def close(self):
        if self.vm.poll() is None:
            self.vm.kill()
            self.vm.wait()
        self.socket.unlink(missing_ok=True)


def said(r):
    return hashlib.sha256(r.stdout).hexdigest()[:12] + ":" + str(len(r.stdout))


def report(kit, program, step, ms, extra=""):
    print(f"{kit:5} {program:17} {step:22} {ms:9.1f} ms {extra}", flush=True)


def prepare(kit):
    disk = HERE / f"disk-{kit}"
    disk.unlink(missing_ok=True)
    with disk.open("wb") as f:
        f.truncate(16 << 30)
    b = Boot(kit, disk)
    try:
        ms, r = b.src("import", HERE / "tree/src")
        report(kit, "-", "import", ms, b.src("hash", "main")[1].stdout.decode().split()[0][:12])
        b.halt()
    finally:
        b.close()
    return disk


def session(kit, disk, program, edit):
    mine = disk.with_suffix(".run")
    mine.unlink(missing_ok=True)
    subprocess.run(["cp", "-c", disk, mine], check=True)
    b = Boot(kit, mine)
    try:
        def build(step, *where):
            ms, r = b.src("build", program, *where)
            sha = Path(r.stdout.decode().strip()).stem
            report(kit, program, step, ms, sha[:12])
            return sha
        first = build("cold")
        for _ in range(3):
            build("warm")
        for step in ("browse after build", "browse again", "browse again"):
            ms, r = b.src("show", "main", program)
            report(kit, program, step, ms, said(r))
        build("warm after browse")
        ms, r = b.src("list", "main", program.rsplit(".", 1)[0])
        report(kit, program, "list after build", ms, said(r))
        ns, name, old, new = edit
        was = b.src("log", "main")[1].stdout.decode()
        commit = re.search(r"[0-9a-f]{64}", was)[0]
        b.src("open", "main", "draft")
        file = (HERE / "tree/src" / (ns.replace(".", "/") + ".g")).read_text()
        text = re.search(rf"(?ms)^(?:const {name} .*?$|fn {name}\b.*?^}}$)", file)[0] + "\n"
        assert old in text, text
        b.src("put", "draft", ns, input=text.replace(old, new, 1).encode())
        drafted = build("draft after edit", "draft")
        assert drafted != first
        build("draft warm", "draft")
        assert build("main beside draft", "main") == first
        b.src("commit", "draft", "edit")
        assert build("main after commit") == drafted
        assert build("the older commit", commit) == first
        b.halt()
        b = Boot(kit, mine)
        assert build("older, after restart", commit) == first
        held = re.search(r"source,.*?([\d.]+) of", b.run("cells").stdout.decode())[1]
        report(kit, program, "MiB held, build only", float(held))
        assert build("main, after restart") == drafted
        for bad in (program + "x", "none.main"):
            ms, r = b.src("build", bad, ok=False)
            report(kit, program, "no such name", ms, f"{r.returncode} {r.stderr.decode().strip()}")
        cells = b.run("cells").stdout.decode()
        report(kit, program, "cells", 0, " | ".join(l for l in cells.splitlines() if "source" in l))
        b.halt()
    finally:
        b.close()
        mine.unlink(missing_ok=True)


if __name__ == "__main__":
    rounds, programs = int(sys.argv[2]), sys.argv[3:]
    disks = {kit: HERE / f"disk-{kit}" for kit in KITS}
    for kit in KITS:
        if not disks[kit].exists():
            prepare(kit)
    for n in range(rounds):
        for program in programs:
            for kit in (list(KITS) if n % 2 == 0 else list(KITS)[::-1]):
                session(kit, disks[kit], program, EDITS[program])
