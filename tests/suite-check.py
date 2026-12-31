#!/usr/bin/env python3
"""Check what tests/suite.py says of a batch when tests fail and links break.

  python3 tests/suite-check.py               # Virtualization in Firecracker's place, no network
  python3 tests/suite-check.py --host parent # over ssh, on a parent set up as docs/firecracker.md says

It makes a worker for this run and deletes it at the end. Every batch must
start each of its tests once, or not at all if it says so: the worker's
console has a line for each start. Run gmake and host/firecracker/package.sh
first.
"""
import argparse
import contextlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import threading
import time
import uuid

sys.path.insert(0, str(Path(__file__).parent))
import suite  # noqa: E402

ROOT = suite.ROOT
BUNDLE = ROOT / "_build/firecracker/bundle"
TESTS = "actors await_results grow live_tails math memory names result_stacks tree".split()
HOME = "${GARDEN_INSTANCES:-$HOME/garden-instances}"
STOP = 4
LOUD = """-- batch.loud: more output than a cell's log holds.
fn main = { for i in 0..40 { print "loud: " i "\\n" } }
"""
CHILD = """-- batch.child: ok, by its own words, and a cell it started has faulted.
-- run: child: ok
fn bad = { assert false }
fn main = {
  if let c = spawn cell bad () then { let _ = await c }
  print "child: ok\\n"
}
"""
REUSED = """-- batch.reused: two cells after each other in one slot.
-- run: reused: ok
fn quiet = {}
fn main = {
  for _ in 0..2 { if let c = spawn cell quiet () then { let _ = await c } }
  print "reused: ok\\n"
}
"""
BROKEN = """-- batch.broken: a program with an error.
fn main = print (1 + "two") "\\n"
"""


class Worker:
    """An instance that lasts as long as the block it is used in."""

    def __init__(self, tmp, host, memory, cpus):
        self.tmp, self.host, self.name = tmp, host, "suite-" + uuid.uuid4().hex[:8]
        self.instance = f"{host}/{self.name}" if host else self.name
        self.machine = {"memory": memory, "cpus": cpus, "initramfs": "suite.cpio", "line": suite.LINE}
        if host is None:
            sys.path.insert(0, str(ROOT / "tests/firecracker"))
            from test import build_standin
            os.environ |= {"GARDEN_INSTANCES": str(tmp / "i"), "GARDEN_RUN": f"--firecracker {build_standin()}"}

    def shell(self, command, ok=True):
        words = ["ssh", "-o", "BatchMode=yes", "--", self.host, command] if self.host else ["sh", "-c", command]
        r = subprocess.run(words, capture_output=True, text=True, timeout=120)
        assert not ok or r.returncode == 0, (command, r.stdout, r.stderr)
        return r.stdout

    def garden(self, verb, *words, ok=True):
        # The bundle is a copy with the worker's image in it.
        return self.shell(" ".join([f"{'garden' if self.host else self.tmp / 'bundle/garden'} host", verb, self.name, *words]), ok)

    def __enter__(self):
        if self.host:
            where = self.shell("dirname $(readlink -f $(command -v garden))").strip()
            subprocess.run(["scp", "-q", self.tmp / "suite.cpio", f"{self.host}:{where}/suite.cpio"], check=True)
        else:
            shutil.copytree(BUNDLE, self.tmp / "bundle")
            shutil.copy(self.tmp / "suite.cpio", self.tmp / "bundle")
        self.boot(True)
        return self

    def boot(self, new=False):
        home = f"{HOME}/{self.name}"
        if new:
            self.shell(f"mkdir -p {home} && dd if=/dev/null of={home}/store bs=1048576 seek=256 2>/dev/null && "
                       f"echo '{json.dumps(self.machine)}' > {home}/instance.json")
        self.garden("boot")

    def console(self):
        return self.shell(f"cat {HOME}/{self.name}/r*/console.log")

    def starts(self):
        return re.findall(r"^bedrock: cell \d+: (test/\d+), ", self.console(), re.M)

    def vm(self):
        return self.shell(f"cat $(ls -td {HOME}/{self.name}/r*/state.json | head -1)")

    def __exit__(self, *_):
        self.garden("halt", ok=False)
        self.shell(f"rm -r {HOME}/{self.name}")
        assert self.name not in self.shell(f"ls {HOME}; ps -Aww -o command= | grep '[/]{self.name}/' || true"), "something is left"


class Trial:
    def __init__(self, worker, tmp):
        self.worker, self.tmp = worker, tmp

    def batch(self, what, tree, roots, status, states, started, *words, connect=suite.Link):
        """One batch, whose tests must end so and start only so often."""
        before = len(self.worker.starts())
        args = suite.options(["run", "-n", self.worker.instance, "--tree", str(tree), "--state", str(self.tmp / "state"), *words, *roots])
        report = suite.run(args, connect)
        assert report["status"] == status, report
        assert [t["state"] for t in report["tests"]] == states, report
        starts = self.worker.starts()[before:]
        assert starts == [f"test/{i}" for i in started], (starts, report)
        print(f"{what}: {report['total']:.2f} s, exit {status}, {report['sent']} B sent, {report['round trips']} round trips", flush=True)
        return report


def failures(trial, tree):
    code, fault, text, slow, loud, broken = (f"batch.{name}.main" for name in ("code", "fault", "text", "slow", "loud", "broken"))
    good = "tests.math.main"
    said = trial.batch("three tests that fail", tree, [code, fault, text], 1, ["failed"] * 3, range(3))["said"]
    for line in ("code.main failed: exited with 3\ncode: 2 + 2 is 5\n", "fault.main failed: faulted\nfault: before the assertion\n",
                 "main:3 assert failed", "text.main failed: exited with 0, but its output is not what its file says\ntext: 5\n"):
        assert line in said, said
    said = trial.batch("a test that does not end", tree, [slow, good], 1, ["failed", "passed"], range(2), "--wait", "2")["said"]
    assert "slow.main failed: it was still running at its deadline\nslow: began\n" in said, said
    report = trial.batch("a program with an error", tree, [broken, good], 1, ["failed", "passed"], [1])
    said = report["said"]
    assert report["tests"][1]["others"] == 0, report
    assert "broken.main refused: " in said and "E008 batch.broken.main" in said, said
    # What is incomplete comes before what failed.
    said = trial.batch("more output than the log holds", tree, [loud, code], 2, ["unknown", "failed"], range(2))["said"]
    assert "loud.main unknown: its output is not all there" in said, said
    # A test is judged by its own cell. The result counts those it does not judge.
    report = trial.batch("tests that start cells", tree, ["batch.child.main", "batch.reused.main", good], 0, ["passed"] * 3, range(3))
    assert [t["others"] for t in report["tests"]] == [1, 2, 0], report
    said = trial.batch("a refused start", tree, [good, code], 2, ["not run"] * 2, [], "--test-memory", "1")["said"]
    assert "its start was refused with -1" in said, said
    file = tree / "tests/tree.g"
    whole = file.read_text()
    file.write_text(whole.replace("tree, edited: ", "tree, late: "))
    said = trial.batch("a compiler past its deadline", tree, [good, "tests.tree.main"], 2, ["passed", "not run"], [0], "--compile-seconds", "0")["said"]
    assert "tree.main not run: the compiler cell passed its deadline" in said, said
    file.write_text(whole)


def forgotten(trial, tree, roots):
    """The client believes that the worker holds another source."""
    held, = (trial.tmp / "state").iterdir()
    file = tree / "tests/math.g"
    file.write_text(file.read_text().replace("-- tests.math:", "-- tests.moth:"))
    held.write_bytes(held.read_bytes().replace(b"-- tests.math:", b"-- tests.moth:"))
    report = trial.batch("a source it does not hold", tree, roots, 0, ["passed"] * len(roots), range(len(roots)))
    assert report["connections"] == 2 and report["sent"] > 7_000_000, report


def nothing_ran():
    """Exit 1 is a test that failed, and here there was none."""
    for words in (["a.main", "a.main"], ["tests.counter.main"], ["--tree", "/nowhere", "a.main"]):
        assert suite.main(["run", "-n", "nowhere", *words]) == 2, words
    print("three runs that start nothing: exit 2", flush=True)


def interruptions(trial, tree):
    good, slow = "tests.math.main", "batch.slow.main"
    three = [good, slow, "tests.names.main"]
    worker = trial.worker

    def when_slow(act):
        """Do it while the second test sleeps."""
        before = worker.console().count("slow: began")

        def wait():
            end = time.monotonic() + 60
            while worker.console().count("slow: began") == before:
                assert time.monotonic() < end
                time.sleep(.1)
            act()
        thread = threading.Thread(target=wait)
        thread.start()
        return thread

    links = []

    class Kept(suite.Link):
        def __init__(self, *args):
            super().__init__(*args)
            links.append(self)

    thread = when_slow(lambda: links[-1].process.kill())
    report = trial.batch("a link cut while a test runs", tree, three, 0, ["passed"] * 3, range(3), connect=Kept)
    thread.join()
    assert report["connections"] == 2, report

    class Deaf(suite.Link):
        """The first link ends once it has sent the job. Its answers are lost."""
        cut = False

        def receive(self):
            if not Deaf.cut:
                Deaf.cut = True
                time.sleep(1)
                self.process.kill()
                raise suite.Lost
            return super().receive()

    report = trial.batch("a link cut before its answers", tree, [good, "tests.names.main"], 0, ["passed"] * 2, range(2), connect=Deaf)
    assert report["connections"] == 2, report

    class Fresh(Deaf):
        """And the worker boots again before the client is back."""
        def __init__(self, *args):
            if Fresh.cut:
                worker.garden("halt", ok=False)
                worker.boot()
            super().__init__(*args)

    Deaf.cut = False
    report = trial.batch("a worker booted again before the answers", tree, [good], 2, ["unknown"], range(1), connect=Fresh)
    assert "may have run" in report["lost"], report

    class Elsewhere(Kept):
        """The worker boots again, and another client's edit is its first batch,
        in the same cell and incarnation. Its base is not held."""
        cut = False

        def __init__(self, *args):
            if Elsewhere.cut:
                worker.garden("halt", ok=False)
                worker.boot()
                args2 = suite.options(["run", "-n", worker.instance, "--tree", str(tree), good])
                other = suite.Run(worker.instance, suite.Link)
                other.submit(suite.make_job(args2, suite.make_job(args2, None, tree, [good], [bytes(64)], True)[1], tree, [good], [bytes(64)], False)[0], 768)
                other.collect()
                assert other.text().startswith("suite: base ") and struct.unpack("<IxxxxQ", other.target) == (1, 1), (other.text(), other.target)
                other.link.close()
            Elsewhere.cut = True
            super().__init__(*args)

    worker.garden("halt", ok=False)
    worker.boot()
    for held in (trial.tmp / "state").iterdir():
        held.unlink()
    thread = when_slow(lambda: links[-1].process.kill())
    report = trial.batch("another client's answer after a new boot", tree, three, 2, ["unknown"] * 3, range(2), connect=Elsewhere)
    thread.join()
    assert report["target"] == "1:1" and report["connections"] == 2, report

    def stop():
        """The client gives up. Another ends the batch."""
        link = suite.Link(worker.instance, dict.fromkeys(("sent", "received", "round trips", "connections"), 0))
        link.send((suite.CELLS, b""))
        row = next(r for r in link.answer(suite.CELL)[0] if r[40:232].startswith(b"suite/"))
        link.send((STOP, row[:4] + bytes(4) + row[32:40]))
        assert link.answer(None)[1] == 0
        link.close()

    thread = when_slow(stop)
    trial.batch("a supervisor stopped", tree, three, 2, ["unknown"] * 3, range(2))
    thread.join()
    cells = re.findall(r"^bedrock: cell \d+: stopped", worker.console(), re.M)
    assert len(cells) >= 2, "its test went on"
    trial.batch("and the batch after it", tree, [good], 0, ["passed"], range(1))

    pid = json.loads(worker.vm())["vm_pid"]
    thread = when_slow(lambda: worker.shell(f"kill -{int(signal.SIGKILL)} {pid}"))
    trial.batch("a worker that dies", tree, three, 2, ["unknown"] * 3, range(2))
    thread.join()
    worker.garden("halt", ok=False)
    worker.boot()
    # It lost the source with its memory, and is told all of it again.
    report = trial.batch("a worker booted again", tree, [good], 0, ["passed"], range(1))
    assert report["connections"] == 2, report


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--host", help="an ssh destination with host/firecracker's bundle on PATH")
    parser.add_argument("--memory", type=int, default=2048)
    parser.add_argument("--cpus", type=int, default=1)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="sc") as tmp:
        tmp = Path(tmp)
        tree = suite.programs.freeze(ROOT / "src", tmp / "src")
        shutil.copytree(ROOT / "tests/fixtures/batch", tree / "batch")
        (tree / "batch/loud.g").write_text(LOUD)
        (tree / "batch/child.g").write_text(CHILD)
        (tree / "batch/reused.g").write_text(REUSED)
        (tree / "batch/broken.g").write_text(BROKEN)
        suite.image(tmp / "suite.cpio")
        roots = [f"tests.{name}.main" for name in TESTS]
        with Worker(tmp, args.host, args.memory, args.cpus) as worker:
            trial = Trial(worker, tmp)
            passed = ["passed"] * len(roots)
            trial.batch("cold", tree, roots, 0, passed, range(9))
            warm = trial.batch("warm", tree, roots, 0, passed, range(9))
            assert warm["worker us"]["compiled"] == 0 and warm["round trips"] == 2, warm
            file = tree / "tests/tree.g"
            file.write_text(file.read_text().replace('"tree: ', '"tree, edited: ').replace("-- run: tree: ", "-- run: tree, edited: "))
            edited = trial.batch("one test edited", tree, roots, 0, passed, range(9))
            assert edited["worker us"]["compiled"] == 1 and edited["round trips"] == 2, edited
            nothing_ran()
            failures(trial, tree)
            forgotten(trial, tree, roots)
            interruptions(trial, tree)
        print("suite: ok, nothing left of the worker")


if __name__ == "__main__":
    main()
