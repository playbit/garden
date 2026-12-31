#!/usr/bin/env python3
"""Run a batch of G tests on a disposable hosted Garden and compare it with an
instance here. Then make tests fail and connections break, and check that
tests/run-batch.py says so.

  python3 tests/hosted-batch.py               # Virtualization in Firecracker's place, no network
  python3 tests/hosted-batch.py --host parent # over ssh, on a parent set up as docs/firecracker.md says
  python3 tests/hosted-batch.py actors tree   # with these tests of src/tests beside math, names and tree

The worker is an instance directory made for this run: an empty store, and an
image with init and a gateway. It has no key, no Source and no approval. It is
halted and deleted at the end. Run gmake and host/firecracker/package.sh first.
"""
import argparse
import contextlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
BUNDLE = ROOT / "_build/firecracker/bundle"
GARDEN = ROOT / "_build/garden"
TESTS = "actors await_results grow live_tails math memory names result_stacks tree".split()
MACHINE = {"memory": 512, "cpus": 1, "initramfs": "service.cpio", "line": "gateway=0 first=1 -- /gateway /start"}
HOME = "${GARDEN_INSTANCES:-$HOME/garden-instances}"
SSH = """#!/bin/sh
# ssh to this Mac: what follows -- <host> runs here
while [ "$1" != -- ]; do shift; done
shift 2
export PATH={bundle}:$PATH GARDEN_INSTANCES={tmp}/i GARDEN_RUN='--firecracker {standin}'
exec sh -c "$*"
"""


class Trial:
    def __init__(self, tmp, host):
        self.tmp, self.host, self.name, self.env = tmp, host or "here", "batch-" + uuid.uuid4().hex[:8], dict(os.environ)
        if host is None:
            sys.path.insert(0, str(ROOT / "tests/firecracker"))
            from test import build_standin
            shim = tmp / "bin/ssh"
            shim.parent.mkdir()
            (tmp / "i").mkdir()
            shim.write_text(SSH.format(bundle=BUNDLE, tmp=tmp, standin=build_standin()))
            shim.chmod(0o755)
            self.env["PATH"] = f"{shim.parent}:{self.env['PATH']}"
        self.worker = f"{self.host}/{self.name}"

    def run(self, *argv, ok=True):
        r = subprocess.run(argv, env=self.env, capture_output=True, text=True, timeout=180)
        assert not ok or r.returncode == 0, (argv, r.returncode, r.stdout, r.stderr)
        return r

    def garden(self, verb, *words, ok=True):
        return self.run(GARDEN, verb, "-n", self.worker, *words, ok=ok)

    def on_host(self, command, ok=True):
        return self.run("ssh", "-o", "BatchMode=yes", "--", self.host, command, ok=ok).stdout

    @contextlib.contextmanager
    def disposable(self):
        """An instance that lasts as long as this block."""
        home = f"{HOME}/{self.name}"
        self.on_host(f"mkdir -p {home} && dd if=/dev/null of={home}/store bs=1048576 seek=256 2>/dev/null && "
                     f"echo '{json.dumps(MACHINE)}' > {home}/instance.json")
        try:
            self.garden("boot")
            yield
        finally:
            self.garden("halt", ok=False)  # a scenario may have ended it
            self.on_host(f"rm -r {home}")
        assert self.name not in self.on_host(f"ls {HOME}; ps -Aww -o command= | grep '[/]{self.name}/' || true"), "something is left"

    def build(self, tree, out, roots):
        pairs = [f"{root}={root.replace('.', '/')}.bin" for root in roots]
        self.run(sys.executable, ROOT / "tools/programs.py", "--build", out, "--tree", tree, "--inputs", ROOT / "_build/native", *pairs)
        return [pair.replace("=", f"={out}/") for pair in pairs]

    def start(self, instance, tree, pairs, *options):
        self.report = self.tmp / "report.json"
        self.report.unlink(missing_ok=True)
        return subprocess.Popen([sys.executable, ROOT / "tests/run-batch.py", "-n", instance, "--tree", tree, "--report", self.report,
                                 *options, *pairs], env=self.env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)

    def batch(self, what, instance, tree, pairs, status, *options):
        began = time.monotonic()
        client = self.start(instance, tree, pairs, *options)
        said = client.communicate(timeout=300)[0]
        assert client.returncode == status, said
        report = json.loads(self.report.read_text())
        print(f"{what}: {time.monotonic() - began:.2f} s, {report['uploaded']} bytes of binaries sent", flush=True)
        return report


def text(report):
    """Each test's state and lines. Numbers differ from run to run, and so does the order of Bedrock's lines."""
    return {t["root"]: (t["sha256"], t["state"], [re.sub(r"\d+(\.\d+)?", "N", line) for line in t["output"] if not line.startswith("bedrock: ")])
            for t in report["tests"]}


def states(report):
    return [t["state"] for t in report["tests"]]


def compare(trial, tree, pairs, edited, edited_pairs):
    """The same bytes here and there: a running instance here first."""
    local = "h" + uuid.uuid4().hex[:3]  # a socket's path has 104 bytes in all
    try:
        trial.run(GARDEN, "boot", "-n", local, "incognito=1", "offscreen=1", "service=0", "network=0", "buildport=0", "gateway=0",
                  ROOT / "_build/apps/gateway.g.bin")
        here = trial.batch("this Mac, cold", local, tree, pairs, 0)
        trial.batch("this Mac, warm", local, tree, pairs, 0)
        trial.batch("this Mac, one test edited", local, edited, edited_pairs, 0)
    finally:
        trial.run(GARDEN, "halt", "-n", local, ok=False)
        for path in (ROOT / "_build").glob(local + ".*"):  # a stopped instance keeps its files
            path.unlink()
    there = trial.batch("worker, cold", trial.worker, tree, pairs, 0)
    assert text(here) == text(there), (here, there)
    assert trial.batch("worker, warm", trial.worker, tree, pairs, 0)["uploaded"] == 0
    changed = trial.batch("worker, one test edited", trial.worker, edited, edited_pairs, 0)
    assert 0 < changed["uploaded"] < there["uploaded"]


def keyless(trial):
    """A request for source is refused, and no binary takes its place."""
    assert "0 binaries, 0 pins" in trial.garden("binaries").stderr + trial.garden("binaries").stdout
    r = trial.garden("run", "tests.math.main", ok=False)
    assert r.returncode and "has no source cell" in r.stderr, r
    assert "0 binaries, 0 pins" in trial.garden("binaries").stderr + trial.garden("binaries").stdout


def failures(trial, tree, bad, slow, good):
    report = trial.batch("three tests that fail", trial.worker, tree, bad, 1)
    code, fault, wrong = report["tests"]
    assert states(report) == ["failed"] * 3 and report["lost"] is None, report
    assert code["why"] == "exited with 3" and code["output"] == ["code: 2 + 2 is 5"], code
    assert fault["why"] == "faulted" and "main:3 assert failed" in fault["output"], fault
    assert "not what its file says" in wrong["why"] and wrong["output"] == ["text: 5"], wrong
    report = trial.batch("a test that does not end", trial.worker, tree, [slow, good], 1, "--wait", "2")
    assert states(report) == ["failed", "passed"] and "still running" in report["tests"][0]["why"], report


def children(pid):
    return [int(word) for word in subprocess.run(["pgrep", "-P", str(pid)], capture_output=True, text=True).stdout.split()]


def interrupted(trial, how, tree, slow, good):
    """Break a run while its second test sleeps. A halt in order is no success."""
    began = lambda: trial.garden("console", "-l", "5000").stdout.count("slow: began")
    before = began()
    client = trial.start(trial.worker, tree, [good, slow, good.replace("math", "names")])
    end = time.monotonic() + 60
    while began() == before:
        assert time.monotonic() < end and client.poll() is None, client.communicate()[0]
        time.sleep(.2)
    mcp, = children(client.pid)
    if how == "halt":
        trial.garden("halt")
    else:
        for pid in children(mcp) if how == "ssh" else [mcp]:
            os.kill(pid, signal.SIGKILL)
    said = client.communicate(timeout=120)[0]
    report = json.loads(trial.report.read_text())
    assert client.returncode == 2 and "INCOMPLETE" in said and report["lost"], said
    assert states(report) == ["unknown" if how == "client" else "passed", "unknown", "not run"], said
    print(f"interrupted ({how}): incomplete, exit 2", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--host", help="an ssh destination with host/firecracker's bundle on PATH")
    parser.add_argument("test", nargs="*", default=TESTS)
    args = parser.parse_args()
    names = sorted({*args.test, "math", "names", "tree"})
    with tempfile.TemporaryDirectory(prefix="hb") as tmp:
        tmp = Path(tmp)
        trial, tree, edited = Trial(tmp, args.host), tmp / "src", tmp / "edited"
        shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
        shutil.copytree(ROOT / "tests/fixtures/batch", tree / "batch")
        shutil.copytree(tree, edited)
        file = edited / "tests/tree.g"
        file.write_text(file.read_text().replace('"tree: ', '"tree, edited: ').replace("-- run: tree: ", "-- run: tree, edited: "))
        roots = [f"tests.{name}.main" for name in names]
        pairs = trial.build(tree, tmp / "a", roots)
        *bad, slow = trial.build(tree, tmp / "a", [f"batch.{name}.main" for name in ("code", "fault", "text", "slow")])
        good = pairs[names.index("math")]
        edited_pairs = trial.build(edited, tmp / "b", roots)
        began = time.monotonic()
        with trial.disposable():
            print(f"worker made and booted: {time.monotonic() - began:.2f} s", flush=True)
            keyless(trial)
            compare(trial, tree, pairs, edited, edited_pairs)
            failures(trial, tree, bad, slow, good)
            for how in ("ssh", "client", "halt"):
                interrupted(trial, how, tree, slow, good)
        print("hosted batch: ok, nothing left of the worker")


if __name__ == "__main__":
    main()
