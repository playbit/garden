#!/usr/bin/env python3
"""Check what tools/test-batch.py says of a batch when tests fail and links break.

  python3 tests/test-batch.py             # workers on this Mac, no network
  python3 tests/test-batch.py --host HOST # over ssh

It puts two workers of its own there and deletes them at the end. Every batch
must start each of its tests once, or not at all if it says so: a worker's
console has a line for each start. Run gmake and gmake firecracker first.
"""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
spec = importlib.util.spec_from_file_location("test_batch", ROOT / "tools/test-batch.py")
tb = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tb)

NINE = "actors await_results grow live_tails math memory names result_stacks tree".split()
MORE = {
    "loud": """-- batch.loud: more output than a cell's log holds.
-- run: loud: 0
fn main = { for i in 0..40 { print "loud: " i "\\n" } }
""",
    "bare": """-- batch.bare: fails, and nothing ends its last line.
-- run: bare: 4
fn main = print "bare: 5"
""",
    "shout": """-- batch.shout: fails, and its log has lost the first lines.
-- run: shout: 0
fn main = {
  for i in 0..40 { print "shout: " i "\\n" }
  exit 3
}
""",
    "child": """-- batch.child: ok, by its own words, and a cell it started has faulted.
-- run: child: ok
fn bad = { assert false }
fn main = {
  if let c = spawn cell bad () then { let _ = await c }
  print "child: ok\\n"
}
""",
    "reused": """-- batch.reused: two cells after each other in one slot.
-- run: reused: ok
fn quiet = {}
fn main = {
  for _ in 0..2 { if let c = spawn cell quiet () then { let _ = await c } }
  print "reused: ok\\n"
}
""",
    "broken": """-- batch.broken: a program with an error.
fn main = print (1 + "two") "\\n"
""",
    "silent": """-- batch.silent: a test that does not say what it prints.
fn main = print "silent\\n"
""",
}


class Workers:
    """Two workers that last as long as the block they are used in."""

    def __init__(self, host):
        self.host, self.chain = host, tb.toolchain()
        tb.PLACE = "garden-check-" + uuid.uuid4().hex[:6]

    def shell(self, command, ok=True):
        r = tb.shell(self.host, command, capture_output=True, text=True, timeout=120)
        assert not ok or r.returncode == 0, (command, r.stdout, r.stderr)
        return r.stdout

    def garden(self, *words, ok=True):
        return self.shell(f"{tb.home(self.chain)}/worker " + " ".join(words), ok)

    def __enter__(self):
        tb.up(tb.options(["up", "-n", self.host, "--count", "2"]))
        return self

    def console(self, name="*"):
        return self.shell(f"cat {tb.home(self.chain)}/i/{name}/r*/console.log 2>/dev/null || true")

    def starts(self, name="*"):
        return re.findall(r"^bedrock: cell \d+: (test/\d+), ", self.console(name), re.M)

    def reboot(self, name="w0"):
        self.garden("halt", name, ok=False)
        self.garden("boot", name)

    def vm(self, name="w0"):
        return json.loads(self.shell(f"cat $(ls -td {tb.home(self.chain)}/i/{name}/r*/state.json | head -1)"))["vm_pid"]

    def __exit__(self, *_):
        assert tb.down(tb.options(["down", "-n", self.host])) == 0
        assert self.shell(f"ls -d {tb.PLACE} 2>/dev/null || true") == "", "something is left"


class Trial:
    def __init__(self, workers, tmp, tree):
        self.workers, self.tmp, self.tree = workers, tmp, tree

    def words(self, *more, tree=None):
        return ["run", "-n", self.workers.host, "--tree", str(tree or self.tree), "--state", str(self.tmp / "state"), *more]

    def batch(self, what, roots, status, states, started, *more, connect=tb.Link):
        """One batch, whose tests must end so and start only so often."""
        before = len(self.workers.starts("w0"))
        report = tb.run(tb.options(self.words(*more, *roots)), connect)
        assert report["status"] == status, report
        assert [t["state"] for t in report["tests"]] == states, report
        starts = self.workers.starts("w0")[before:]
        assert starts == [f"test/{i}" for i in started], (starts, report)
        link = report["link"]
        print(f"{what}: {report['seconds']:.2f} s, exit {status}, {link['sent']} B sent, {link['round trips']} round trips", flush=True)
        return report

    def cli(self, *more, tree=None):
        """The command itself, in a group of its own as a terminal has it."""
        env = dict(os.environ, PYTHONPATH=str(ROOT / "tools"))
        code = ("import importlib.util as u, sys; s = u.spec_from_file_location('tb', sys.argv[1]); m = u.module_from_spec(s); "
                "s.loader.exec_module(m); m.PLACE = sys.argv[2]; sys.exit(m.main(sys.argv[3:]))")
        return subprocess.Popen([sys.executable, "-c", code, ROOT / "tools/test-batch.py", tb.PLACE, *self.words(*more, tree=tree)],
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env, start_new_session=True)


def failures(trial, tree):
    code, fault, text, slow, loud, broken = (f"batch.{name}.main" for name in ("code", "fault", "text", "slow", "loud", "broken"))
    good = "tests.math.main"
    said = trial.batch("three tests that fail", [code, fault, text], 1, ["failed"] * 3, range(3))["said"]
    for line in ("code.main failed: exited with 3\ncode: 2 + 2 is 5\n", "fault.main failed: faulted\nfault: before the assertion\n",
                 "main:3 assert failed", "text.main failed: exited with 0, but its output is not what its file says\ntext: 5\n"):
        assert line in said, said
    # Neither Bedrock's words on a fault nor this print end their last line.
    for root, why in (("batch.bare.main", "is not what its file says\nbare: 5\n"), (fault, "faulted\nfault: before")):
        said = trial.batch("an output without a last newline", [good, root], 1, ["passed", "failed"], range(2))["said"]
        assert why in said, said
    said = trial.batch("a test that fails and prints too much", ["batch.shout.main"], 1, ["failed"], range(1))["said"]
    assert "shout.main failed: exited with 3" in said, said
    said = trial.batch("a test that does not end", [slow, good], 1, ["failed", "passed"], range(2), "--wait", "2")["said"]
    assert "slow.main failed: it was still running at its deadline\nslow: began\n" in said, said
    report = trial.batch("a program with an error", [broken, good], 1, ["failed", "passed"], [1])
    said = report["said"]
    assert report["tests"][1]["others"] == 0, report
    assert "broken.main refused: " in said and "E008 batch.broken.main" in said, said
    # What is incomplete comes before what failed.
    said = trial.batch("more output than the log holds", [loud, code], 2, ["unknown", "failed"], range(2))["said"]
    assert "loud.main unknown: its output is not all there" in said, said
    # A test is judged by its own cell, so child passes though its child faults.
    # The result has an estimate of the cells that nobody judged.
    report = trial.batch("tests that start cells", ["batch.child.main", "batch.reused.main", good], 0, ["passed"] * 3, range(3))
    assert [t["others"] > 0 for t in report["tests"]] == [True, True, False], report
    said = trial.batch("a refused start", [good, code], 2, ["not run"] * 2, [], "--test-memory", "1")["said"]
    assert "its start was refused with -1" in said, said
    file = tree / "tests/tree.g"
    whole = file.read_text()
    file.write_text(whole.replace("tree, edited: ", "tree, late: "))
    said = trial.batch("a compiler past its deadline", [good, "tests.tree.main"], 2, ["passed", "not run"], [0], "--compile-seconds", "0")["said"]
    assert "tree.main not run: the compiler cell passed its deadline" in said, said
    file.write_text(whole)


def many(trial, tree):
    """As many as a batch takes, each with more to say than the log has room for."""
    names = [f"many_{i}" for i in range(tb.TESTS_MAX)]
    for name in names:
        (tree / f"batch/{name}.g").write_text(f'-- batch.{name}: fails.\n-- run: {name}: ok\nfn main = print "{name}: {"no " * 60}\\n"\n')
    subprocess.run(["git", "-C", tree, "add", "."], check=True)
    n = len(names)
    report = trial.batch("the most tests, and all fail", [f"batch.{name}.main" for name in names], 1, ["failed"] * n, range(n))
    assert "many_0.main failed" in report["said"] and "batch: and more" in report["said"], report
    for name in names:
        (tree / f"batch/{name}.g").unlink()


def forgotten(trial, tree, roots):
    """The client believes that the worker holds another source."""
    held, = (trial.tmp / "state").glob("*.w0")
    file = tree / "tests/math.g"
    whole = file.read_text()
    file.write_text(whole.replace("-- tests.math:", "-- tests.moth:"))
    held.write_bytes(held.read_bytes().replace(b"-- tests.math:", b"-- tests.moth:"))
    report = trial.batch("a source it does not hold", roots, 0, ["passed"] * len(roots), range(len(roots)))
    assert report["link"]["sent"] > 7_000_000, report
    file.write_text(whole)


def nothing_ran(trial, tree):
    """Exit 1 is a test that failed, and here there was none."""
    before = len(trial.workers.starts())

    def refused(what, said, *more):
        client = trial.cli(*more)
        out = client.communicate()[0]
        assert client.returncode == 2 and said in out, (what, client.returncode, out)
        print(f"{what}: exit 2, nothing ran", flush=True)

    good = "tests.math.main"
    refused("a test named twice", "name each test once", good, good)
    refused("a test that says nothing", "does not say what it prints", "batch.silent.main")
    refused("a test that keeps data", "needs another environment", "tests.counter.main")
    refused("a tree outside git", "not in a git checkout", "--tree", str(trial.tmp), good)
    refused("a test that is not there", "there is no test tests.mathh.main", good, "mathh")
    refused("a file without that test", "there is no test tests.math.other", "tests.math.other")
    shutil.move(tree / "batch", trial.tmp / "moved")
    (tree / "batch").symlink_to(trial.tmp / "moved")
    refused("a link to another directory", "is not a file that git tracks", good)
    (tree / "batch").unlink()
    shutil.move(trial.tmp / "moved", tree / "batch")
    stray = tree / "batch/stray.g"
    stray.write_text("const SECRET str = \"1\"\n")
    refused("a file that git does not track", "stray.g is not a file that git tracks", good)
    stray.unlink()
    stray.symlink_to("/etc/hosts")
    refused("a link to another file", "stray.g is not a file that git tracks", good)
    stray.unlink()
    platform = tree / "sys/platform.g"
    whole = platform.read_text()
    platform.write_text(whole + "-- more\n")
    refused("a generated file with more in it", "platform.g is not a file that git tracks", good)
    platform.write_text(whole)
    assert len(trial.workers.starts()) == before
    client = trial.cli("--report", "/nonexistent/report.json", good)
    out = client.communicate()[0]
    assert client.returncode == 2 and "passed   tests.math.main" in out and "nothing ran" not in out, (client.returncode, out)
    print("a report that cannot be written: exit 2", flush=True)


def toolchains(trial):
    """A checkout whose compiler, Bedrock or supervisor is not the worker's."""
    ours = trial.workers.chain
    # The compiler's source is edited, and nothing is built since.
    source = tb.worker_source(trial.tmp / "worker")
    assert tb.toolchain(source) == ours
    file = source / "sys/compiler/instance.g"
    text = file.read_text()
    assert "too many function instances" in text
    file.write_text(text.replace("too many function instances", "far too many function instances"))
    assert tb.toolchain(source) != ours
    other = "0" * 64
    roots = ["tests.math.main"]
    toolchain, tb.toolchain = tb.toolchain, lambda: other
    try:
        report = trial.batch("a toolchain without workers", roots, 2, ["not run"], [])
    finally:
        tb.toolchain = toolchain
    assert "has no worker of this checkout's toolchain" in report["lost"], report
    # The worker checks too, whatever its directory is called.
    trial.workers.shell(f"ln -s {ours[:12]} {tb.home(other)}")
    tb.toolchain = lambda: other
    try:
        report = trial.batch("a stale toolchain", roots, 2, ["not run"], [])
    finally:
        tb.toolchain = toolchain
        trial.workers.shell(f"rm {tb.home(other)}")
    assert f"the worker has toolchain {ours[:12]} and this checkout 000000000000" in report["lost"], report


def together(trial, tree):
    """Two agents with different revisions, at once. Each has its own answer."""
    second = trial.tmp / "second"
    shutil.copytree(tree, second, symlinks=True)
    for where, word in ((tree, "first"), (second, "second")):
        file = where / "tests/math.g"
        file.write_text(file.read_text() + f"\n-- The {word} agent's.\nconst AGENT str = \"{word}\"\n")
    broken = second / "tests/names.g"
    broken.write_text(re.sub(r"^-- run: .*$", "-- run: something else", broken.read_text(), count=1, flags=re.M))
    roots = ["batch.slow.main", "tests.math.main", "tests.names.main"]
    began = time.monotonic()
    clients = [trial.cli("--report", str(trial.tmp / f"{i}.json"), *roots, tree=where) for i, where in enumerate((tree, second, tree))]
    said = [client.communicate()[0] for client in clients]
    reports = [json.loads((trial.tmp / f"{i}.json").read_text()) for i in range(3)]
    assert [c.returncode for c in clients] == [0, 1, 0], said
    assert [t["state"] for t in reports[1]["tests"]] == ["passed", "passed", "failed"], said
    assert reports[0]["source"] == reports[2]["source"] != reports[1]["source"]
    waited = [r["link"]["queued"] for r in reports]
    assert {r["worker"] for r in reports} == {"w0", "w1"} and sum(w > 10 for w in waited) == 1, waited
    print(f"three clients, two revisions, two workers: {time.monotonic() - began:.2f} s, waited {waited} s", flush=True)
    (tree / "tests/math.g").write_text((tree / "tests/math.g").read_text().partition("\n-- The first")[0] + "\n")


def interruptions(trial):
    good, slow = "tests.math.main", "batch.slow.main"
    three = [good, slow, "tests.names.main"]
    workers = trial.workers

    def when_slow(act):
        """Do it while the second test sleeps."""
        before = workers.console("w0").count("slow: began")

        def wait():
            end = time.monotonic() + 60
            while workers.console("w0").count("slow: began") == before:
                assert time.monotonic() < end
                time.sleep(.1)
            act()
        thread = threading.Thread(target=wait)
        thread.start()
        return thread

    links = []

    class Kept(tb.Link):
        def __init__(self, *args, **more):
            super().__init__(*args, **more)
            links.append(self)

    # Later than a lost link may take to come back, and with questions between.
    asked, patience, tb.ASK_SECONDS, tb.PATIENCE = tb.ASK_SECONDS, tb.PATIENCE, 1, 5
    thread = when_slow(lambda: (time.sleep(6), links[-1].process.kill()))
    report = trial.batch("a link cut while a test runs", three, 0, ["passed"] * 3, range(3), connect=Kept)
    thread.join()
    assert report["link"]["connections"] == 2, report

    stopped = workers.vm()
    answer, tb.ANSWER_SECONDS = tb.ANSWER_SECONDS, 3
    full = tb.Link((workers.host, workers.chain), dict(report["link"]), "w0")
    full.process.kill()
    full.process = subprocess.Popen(["sleep", "60"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0)
    os.set_blocking(full.process.stdin.fileno(), False)
    try:
        full.send((tb.PUSH, bytes(1 << 20)))
        raise AssertionError("a worker that reads nothing took a piece")
    except tb.Lost:
        full.process.kill()
    thread = when_slow(lambda: workers.shell(f"kill -{int(signal.SIGSTOP)} {stopped}"))
    report = trial.batch("a worker that hangs", three, 2, ["unknown"] * 3, range(2))
    thread.join()
    workers.shell(f"kill -{int(signal.SIGCONT)} {stopped}")
    tb.ASK_SECONDS, tb.PATIENCE, tb.ANSWER_SECONDS = asked, patience, answer

    class Deaf(tb.Link):
        """The first link ends once it has sent the job. Its answers are lost."""
        cut = False

        def receive(self):
            if not Deaf.cut:
                Deaf.cut = True
                time.sleep(1)
                self.process.kill()
                raise tb.Lost
            return super().receive()

    report = trial.batch("a link cut before its answers", [good, "tests.names.main"], 0, ["passed"] * 2, range(2), connect=Deaf)
    assert report["link"]["connections"] == 2, report

    class Fresh(Deaf):
        """And the worker boots again before the client is back."""
        def __init__(self, *args, **more):
            if Fresh.cut:
                workers.reboot()
            super().__init__(*args, **more)

    Deaf.cut = False
    report = trial.batch("a worker booted again before the answers", [good], 2, ["unknown"], range(1), connect=Fresh)
    assert "may have run" in report["lost"], report

    class Elsewhere(Kept):
        """The worker boots again, and another client's batch is its first, in
        the same cell and incarnation."""
        cut = False

        def __init__(self, *args, **more):
            if Elsewhere.cut:
                workers.reboot()
                other = tb.run(tb.options(trial.words("--state", str(trial.tmp / "other"), "tests.names.main")))
                assert other["status"] == 0 and other["target"] == "1:1", other
            Elsewhere.cut = True
            super().__init__(*args, **more)

    workers.reboot()
    for held in (trial.tmp / "state").iterdir():
        held.unlink()
    thread = when_slow(lambda: links[-1].process.kill())
    report = trial.batch("another client's answer after a new boot", three, 2, ["unknown"] * 3, [0, 1, 0], connect=Elsewhere)
    thread.join()
    assert report["target"] == "1:1" and report["link"]["connections"] == 2, report

    # A client whose worker booted again gives up. The batch that is now in
    # the cell of its own is another's.
    place, meter = (workers.host, workers.chain), dict(report["link"])
    workers.reboot()
    gone = tb.Batch(place, tb.Link(place, meter, "w0"), meter)
    gone.target = tb.struct.pack("<IIQ", 1, 0, 2)  # after the one that said it holds no source
    thread = when_slow(lambda: stops.append(gone.stop()))
    stops = []
    report = trial.batch("another client that gives up", three, 0, ["passed"] * 3, range(3))
    thread.join()
    gone.link.close()
    assert report["target"] == "1:2" and stops == [False], (report, stops)

    def leave(number, again=None):
        """The client is told to end, as Ctrl-C or a harness does."""
        before, began = len(workers.starts("w0")), workers.console("w0").count("slow: began")
        client = trial.cli(*three)
        while workers.console("w0").count("slow: began") == began:
            assert client.poll() is None, client.communicate()
            time.sleep(.1)
        os.killpg(client.pid, number)
        if again is not None:
            time.sleep(again)
            os.killpg(client.pid, number)
        return client, client.communicate()[0], before

    client, said, before = leave(signal.SIGINT)
    assert client.returncode == 2 and "interrupted, and the batch was stopped" in said and "3 unknown" in said, said
    assert len(workers.starts("w0")) - before == 2
    client, said, before = leave(signal.SIGINT, .03)
    assert client.returncode == 2 and "interrupted, and the batch was stopped" in said and len(workers.starts("w0")) - before == 2, said
    report = trial.batch("Ctrl-C, and the batch after it", [good], 0, ["passed"], range(1))
    assert report["seconds"] < 15, report
    client, said, before = leave(signal.SIGKILL)
    report = tb.run(tb.options(trial.words(good)))  # the other worker is free
    assert report["worker"] == "w1" and report["status"] == 0, report
    while len(workers.starts("w0")) - before < 3:
        time.sleep(.2)
    time.sleep(2)
    assert len(workers.starts("w0")) - before == 3
    print("a client that is killed: its batch runs out, and the next client has the other worker", flush=True)

    pid = workers.vm()
    thread = when_slow(lambda: workers.shell(f"kill -{int(signal.SIGKILL)} {pid}"))
    trial.batch("a worker that dies", three, 2, ["unknown"] * 3, range(2))
    thread.join()
    # It lost the source with its memory, and is told all of it again.
    workers.garden("halt", "w0", ok=False)
    trial.batch("a worker that boots for a batch", [good], 0, ["passed"], range(1))


def down(trial):
    """While clients wait for workers, and what an `up` that was cut off left."""
    workers = trial.workers
    other = tb.home("f" * 64)
    workers.shell(f"mkdir {other}.part; touch {other}.part/Image")
    assert tb.down(tb.options(["down", "-n", workers.host, "--toolchain", "f" * 12])) == 0
    assert workers.shell(f"ls -d {other}* 2>/dev/null || true") == ""
    # A toolchain that an edit has renamed: its workers are not overlooked.
    assert tb.down(tb.options(["down", "-n", workers.host, "--toolchain", "e" * 12])) == 1
    before = workers.console().count("slow: began")
    clients = [trial.cli("batch.slow.main") for _ in range(6)]
    while workers.console().count("slow: began") < before + 2:
        time.sleep(.1)
    assert tb.down(tb.options(["down", "-n", workers.host])) == 0
    for client in clients:
        said = client.communicate()[0]
        assert client.returncode == 2 and ("1 unknown" in said or "1 not run" in said), said
    print("down, with two batches running and four clients waiting: nothing is left", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--host", default="local", help="an ssh destination")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="tb") as tmp:
        tmp = Path(tmp)
        tree = tb.programs.freeze(ROOT / "src", tmp / "src")
        shutil.rmtree(tree / "c", ignore_errors=True)
        shutil.copytree(ROOT / "tests/fixtures/batch", tree / "batch")
        for name, text in MORE.items():
            (tree / f"batch/{name}.g").write_text(text)
        (tree / ".gitignore").write_text("/sys/platform.g\n")
        for words in (["init", "-q"], ["add", "."]):
            subprocess.run(["git", "-C", tree, *words], check=True)
        roots = [f"tests.{name}.main" for name in NINE]
        with Workers(args.host) as workers:
            trial = Trial(workers, tmp, tree)
            passed = ["passed"] * len(roots)
            trial.batch("cold", roots, 0, passed, range(9))
            warm = trial.batch("warm", roots, 0, passed, range(9))
            assert warm["guest us"]["compiled"] == 0 and warm["link"]["round trips"] == 2, warm
            file = tree / "tests/tree.g"
            file.write_text(file.read_text().replace('"tree: ', '"tree, edited: ').replace("-- run: tree: ", "-- run: tree, edited: "))
            edited = trial.batch("one test edited", roots, 0, passed, range(9))
            assert edited["guest us"]["compiled"] == 1 and edited["link"]["round trips"] == 2, edited
            nothing_ran(trial, tree)
            toolchains(trial)
            failures(trial, tree)
            many(trial, tree)
            forgotten(trial, tree, roots)
            together(trial, tree)
            interruptions(trial)
            down(trial)
        print("test-batch: ok, nothing left of the workers")


if __name__ == "__main__":
    main()
