#!/usr/bin/env python3
"""Time a batch built here and run on a Garden against one that a Garden
builds and runs, here and on another machine.

  python3 tests/suite-measure.py --driver RUN_BATCH.py [--host parent] [--rounds N] [--tests FILE] --out FILE.json

RUN_BATCH.py is tests/run-batch.py of the branch claude/hosted-batch-driver.
Its instances and tests/suite.py's all stay up for the run. A round makes
each arm run cold, unchanged and after one edit, one arm after the other, so
that other work on the machine meets all of them. The arm that goes first
changes each round. Every round has an edit of
its own. The parent is set up as docs/firecracker.md says.
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import sys
import tempfile
import threading
import time
import uuid

sys.path.insert(0, str(Path(__file__).parent))
import suite  # noqa: E402

ROOT = suite.ROOT
KEEP = ROOT / "tests/suite-keep.py"
BUNDLE = ROOT / "_build/firecracker/bundle"
TESTS = "actors await_results grow live_tails math memory names result_stacks tree".split()
HOME = "${GARDEN_INSTANCES:-$HOME/garden-instances}"
SSH = """#!/bin/sh
# ssh to `here` runs what follows on this Mac
case " $* " in *" -- here "*) ;; *) exec ${SUITE_SSH:-/usr/bin/ssh} "$@";; esac
while [ "$1" != -- ]; do shift; done
shift 2
exec sh -c "$*"
"""
SERVICE = "gateway=0 first=1 -- /gateway /start"


def cpu(pid):
    said = subprocess.run(["ps", "-o", "time=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    seconds = 0.
    for part in said.split(":") if said else ():
        seconds = seconds * 60 + float(part)
    return seconds


def holder(path):
    """The virtual machine's process, which has the store open."""
    said = subprocess.run(["lsof", "-F", "pc", str(path)], capture_output=True, text=True).stdout.splitlines()
    return next((int(a[1:]) for a, b in zip(said, said[1:]) if a[0] == "p" and "Virtua" in b), None)


class Compiler(threading.Thread):
    """CPU of the compiler's VM of one tools/programs.py, which lasts a second."""

    def __init__(self, parent):
        super().__init__(daemon=True)
        self.parent, self.seconds, self.done = parent, 0., False
        self.start()

    def run(self):
        vm = None
        while not self.done:
            if not vm:
                rows = subprocess.run(["pgrep", "-lf", "-P", str(self.parent), "disk="], capture_output=True, text=True).stdout
                disk = rows.partition("disk=")[2].split(" ")[0]
                vm = disk and holder(disk)
            else:
                self.seconds = max(self.seconds, cpu(vm))
            time.sleep(.02)


class Bench:
    def __init__(self, tmp, args):
        self.tmp, self.args, self.rows, self.edits = tmp, args, [], 0
        sys.path.insert(0, str(ROOT / "tests/firecracker"))
        from test import build_standin
        (tmp / "bin").mkdir()
        (tmp / "bin/ssh").write_text(SSH)
        (tmp / "bin/ssh").chmod(0o755)
        shutil.copytree(BUNDLE, tmp / "bundle")
        suite.image(tmp / "bundle/suite.cpio")
        os.environ |= {"PATH": f"{tmp}/bin:{tmp}/bundle:{os.environ['PATH']}", "GARDEN_INSTANCES": f"{tmp}/i",
                       "GARDEN_RUN": f"--firecracker {build_standin()}"}
        self.vms, self.boots, self.kept = {}, [], None
        if args.keep:
            subprocess.run([sys.executable, KEEP, "image", tmp / "keep.cpio"], check=True)

    def shell(self, host, command, ok=True):
        r = subprocess.run(["ssh", "-o", "BatchMode=yes", "--", host, command], capture_output=True, text=True, timeout=120)
        assert not ok or r.returncode == 0, (command, r.stdout, r.stderr)
        return r.stdout

    def boot(self, host, name, memory, cpus, image, line):
        home, how = f"{HOME}/{name}", json.dumps({"memory": memory, "cpus": cpus, "initramfs": image, "line": line})
        self.shell(host, f"mkdir -p {home} && dd if=/dev/null of={home}/store bs=1048576 seek=1024 2>/dev/null && echo '{how}' > {home}/instance.json")
        began = time.monotonic()
        self.shell(host, f"garden host boot {name}")
        self.boots.append(["boot", host, image, round(time.monotonic() - began, 3)])
        if host == "here":
            self.vms[name] = holder(self.tmp / "i" / name / "store")

    def halt(self, host, name):
        began = time.monotonic()
        self.shell(host, f"garden host halt {name}", ok=False)
        self.boots.append(["halt", host, name[:1], round(time.monotonic() - began, 3)])
        self.shell(host, f"rm -r {HOME}/{name}")
        self.vms.pop(name, None)

    def keep(self, turn):
        """The compiler's VM, as large as a worker, for the builds of a round."""
        self.door, disk = self.tmp / f"k{turn}", self.tmp / f"k{turn}.disk"
        began = time.monotonic()
        self.kept = subprocess.Popen([sys.executable, KEEP, "serve", "--image", self.tmp / "keep.cpio", "--socket", self.door, "--disk", disk,
                                      "--memory", str(self.args.memory)], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        said = b""
        while b"keep: ready" not in said:
            line = self.kept.stdout.readline()
            assert line, said
            said += line
        threading.Thread(target=self.kept.stdout.read, daemon=True).start()
        self.boots.append(["boot", "here", "keep.cpio", round(time.monotonic() - began, 3)])
        self.vms["k"] = holder(disk)

    def drop(self):
        if self.kept:
            self.kept.terminate()
            self.kept.wait()
            self.kept = None
            self.vms.pop("k", None)

    def timed(self, words, vm=None, compiler=False, env=None):
        """Seconds, CPU of the client and its children, CPU of a VM here."""
        vm_before = cpu(vm) if vm else 0
        began = time.monotonic()
        with open(self.tmp / "said", "w") as said:
            process = subprocess.Popen(words, stdout=said, stderr=said, env=dict(os.environ, **(env or {})))
            watch = Compiler(process.pid) if compiler else None
            # What it and its own children used, and nothing of the watch.
            _, status, used = os.wait4(process.pid, 0)
            process.returncode = status
        seconds = time.monotonic() - began
        extra = 0
        if watch:
            watch.done = True
            watch.join()
            extra = watch.seconds
        assert status == 0, (tmp_text(self.tmp / "said"), words)
        return {"wall": seconds, "client cpu": used.ru_utime + used.ru_stime,
                "vm cpu": (cpu(vm) - vm_before if vm else 0) + extra}

    def note(self, turn, arm, case, **values):
        self.rows.append({"round": turn, "arm": arm, "case": case, "load": os.getloadavg()[0], **values})

    def build(self, turn, case, tree, out, roots, kept=False):
        pairs = [f"{root}={root.replace('.', '/')}.bin" for root in roots]
        tool = [KEEP, "build", "--socket", self.door, "--"] if kept else [ROOT / "tools/programs.py"]
        cost = self.timed([sys.executable, *tool, "--build", out, "--tree", tree, "--inputs", ROOT / "_build/native", *pairs],
                          self.vms["k"] if kept else None, compiler=not kept, env={"GARDEN_PROGRAM_CACHE": f"{out}.cache"})
        self.note(turn, "build kept" if kept else "build here", case, **cost)
        return [pair.replace("=", f"={out}/") for pair in pairs]

    def ran(self, turn, case, where, instance, tree, pairs, name=None):
        report = self.tmp / "report.json"
        cost = self.timed([sys.executable, self.args.driver, "-n", instance, "--tree", tree, "--report", report, *pairs], self.vms.get(name))
        self.note(turn, f"run {where}", case, sent=json.loads(report.read_text())["uploaded"], **cost)

    def both(self, turn, case, where, instance, tree, roots, memory, workers, name=None):
        report = self.tmp / "report.json"
        words = ["run", "-n", instance, "--tree", tree, "--state", self.tmp / "state", "--memory", memory, "--workers", workers,
                 "--report", report, *roots]
        cost = self.timed([str(w) for w in (sys.executable, ROOT / "tests/suite.py", *words)], self.vms.get(name))
        said = json.loads(report.read_text())
        self.note(turn, f"suite {where}", case, sent=said["sent"], received=said["received"], trips=said["round trips"],
                  seconds=said["seconds"], worker=said["worker us"], hashes=[t["sha256"] for t in said["tests"]], **cost)

    def edited(self, tree, copy):
        self.edits += 1
        shutil.copytree(tree, copy)
        file = copy / "tests/tree.g"
        file.write_text(file.read_text().replace('"tree: ', f'"tree, edit {self.edits}: ').replace("-- run: tree: ", f"-- run: tree, edit {self.edits}: "))
        return copy


def tmp_text(path):
    return path.read_text()[-3000:]


def rounds(bench, args, tree, roots):
    """The arms. A worker that only runs tests has the 512 MiB of PR 1039's."""
    hosts = [("here", "this Mac")] + ([(args.host, "there")] if args.host else [])
    for turn in range(args.rounds):
        ident = uuid.uuid4().hex[:4]
        kinds = [("r", 512, 1, "service.cpio", SERVICE), ("s", args.memory, 1, "suite.cpio", suite.LINE)]
        wide = [("w", 2048, 4, "suite.cpio", suite.LINE), ("q", 2048, 4, "service.cpio", SERVICE)] if args.wide else []
        if args.keep:
            wide.append(("v", 512, 1, "service.cpio", SERVICE))
        plan = [(host, kind) for host, _ in hosts for kind in kinds] + [("here", kind) for kind in wide]
        instances = []
        out = bench.tmp / f"b{turn}"
        try:
            for host, (kind, *how) in plan:
                instances.append((host, kind + ident))
                bench.boot(host, kind + ident, *how)
            if args.keep:
                bench.keep(turn)
            for case in ("cold", "unchanged", "edited"):
                at = tree if case != "edited" else bench.edited(tree, bench.tmp / f"e{turn}")

                def present():
                    pairs = bench.build(turn, case, at, out, roots)
                    for host, where in hosts:
                        bench.ran(turn, case, where, f"{host}/r{ident}", at, pairs, "r" + ident if host == "here" else None)
                    if args.wide:
                        bench.ran(turn, case, "this Mac, 4 vCPUs", f"here/q{ident}", at, pairs, "q" + ident)

                def supervised(host, where):
                    name = "s" + ident
                    bench.both(turn, case, where, name if host == "here" else f"{host}/{name}", at, roots, args.memory - 128, 1, name if host == "here" else None)

                def reused():
                    pairs = bench.build(turn, case, at, f"{out}k", roots, True)
                    bench.ran(turn, case, "after the kept VM", f"here/v{ident}", at, pairs, "v" + ident)

                arms = [present] + ([reused] if args.keep else []) + [lambda h=h: supervised(*h) for h in hosts]
                if args.wide:
                    arms.append(lambda: bench.both(turn, case, "this Mac, 4 vCPUs", "w" + ident, at, roots, 1024, 4, "w" + ident))
                for i in range(len(arms)):  # another one first each round
                    arms[(turn + i) % len(arms)]()
        finally:
            bench.drop()
            for host, name in instances:
                bench.halt(host, name)
        print(f"round {turn + 1}, load {os.getloadavg()[0]:.0f}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--driver", type=Path, required=True)
    parser.add_argument("--host", help="an ssh destination with host/firecracker's bundle and suite.cpio on PATH")
    parser.add_argument("--rounds", type=int, default=5)
    parser.add_argument("--memory", type=int, default=1024, help="MiB of a worker that compiles as well")
    parser.add_argument("--wide", action="store_true", help="also workers with four vCPUs")
    parser.add_argument("--keep", action="store_true", help="also a compiler VM that stays up between builds")
    parser.add_argument("--tests", type=Path, help="a JSON list of roots, nine tests if not given")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    roots = json.loads(args.tests.read_text()) if args.tests else [f"tests.{name}.main" for name in TESTS]
    with tempfile.TemporaryDirectory(prefix="sm") as tmp:
        tmp = Path(tmp)
        bench = Bench(tmp, args)
        tree = suite.programs.freeze(ROOT / "src", tmp / "src")
        rounds(bench, args, tree, roots)
        args.out.write_text(json.dumps({"tests": len(roots), "memory": args.memory, "boots": bench.boots, "rows": bench.rows}, indent=1) + "\n")
    for arm in dict.fromkeys(row["arm"] for row in bench.rows):
        for case in ("cold", "unchanged", "edited"):
            rows = [r for r in bench.rows if (r["arm"], r["case"]) == (arm, case)]
            print(f"{arm:32} {case:10}" + "".join(f"  {key} {statistics.median(r[key] for r in rows):.2f} ({min(r[key] for r in rows):.2f}-{max(r[key] for r in rows):.2f})"
                                                   for key in ("wall", "client cpu", "vm cpu")))


if __name__ == "__main__":
    main()
