"""tools/check-once.py: when a check runs and when an earlier pass stands for it.

A program of this test's own appends a line to `ran` each time, so a count of
lines is a count of runs. Every case has a cache of its own.
"""
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time

TOOL = Path(__file__).resolve().parents[1] / "tools/check-once.py"
PROGRAM = """#!/bin/sh
echo $$ >> "$RAN"
while [ -e "$HOLD" ]; do sleep 0.05; done
cat "$2" > /dev/null 2>&1
[ ! -e "$FAIL" ]
"""


# The tool, but a TERM comes when the program runs and Popen has not returned.
EARLY = """
import os, runpy, signal, subprocess, sys
start = subprocess.Popen._execute_child
def early(self, *words, **named):
    start(self, *words, **named)
    print(self.pid, flush=True)
    os.kill(os.getpid(), signal.SIGTERM)
    os.kill(os.getpid(), signal.SIGTERM)
subprocess.Popen._execute_child = early
sys.argv = sys.argv[1:]
sys.path.insert(0, os.path.dirname(sys.argv[0]))
runpy.run_path(sys.argv[0], run_name="__main__")
"""


class Trees:
    """Two directories with the same program and scenario, and one cache."""

    def __init__(self, tmp):
        self.ran, self.hold, self.fail = tmp / "ran", tmp / "hold", tmp / "fail"
        self.env = dict(os.environ, GARDEN_PROGRAM_CACHE=str(tmp / "cache"), RAN=str(self.ran), HOLD=str(self.hold), FAIL=str(self.fail))
        for tree in (tmp / "a", tmp / "b"):
            tree.mkdir()
            (tree / "program").write_text(PROGRAM)
            (tree / "program").chmod(0o755)
            (tree / "scenario").write_text("one")
        self.a, self.b = tmp / "a", tmp / "b"

    def start(self, tree, *words, build=os.getpid(), **env):
        return subprocess.Popen([sys.executable, "-B", TOOL, str(build), "./program", *(words or ("check", "scenario"))], cwd=tree,
                                env=self.env | env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True)

    def run(self, tree, *words, status=0, **env):
        process = self.start(tree, *words, **env)
        _, said = process.communicate(timeout=30)
        assert process.returncode == status, (process.returncode, said)
        return said

    def runs(self):
        return len(self.ran.read_text().splitlines()) if self.ran.exists() else 0

    def until(self, runs):
        end = time.monotonic() + 30
        while self.runs() < runs:
            assert time.monotonic() < end, "the program did not start"
            time.sleep(0.01)


def gone(pid):
    end = time.monotonic() + 30
    try:
        while time.monotonic() < end:
            os.kill(pid, 0)
            time.sleep(0.01)
    except ProcessLookupError:
        return
    raise AssertionError("the program outlived its check")


def reused(t):
    t.run(t.a)
    assert str(t.a.resolve()) in t.run(t.b) and t.runs() == 1
    (t.b / "scenario").write_text("two")
    t.run(t.b)
    assert t.runs() == 2, "another scenario is another check"
    t.run(t.a, "explore", "scenario")
    assert t.runs() == 3, "so are other words"
    with (t.a / "program").open("a") as program:
        program.write("# built again\n")
    t.run(t.a)
    assert t.runs() == 4, "and another program"
    t.run(t.a, GARDEN_PROGRAM_CACHE="")
    assert t.runs() == 5, "without a cache every check runs"


def failed(t):
    """A failure is no pass, and every tree sees it."""
    t.fail.touch()
    t.run(t.a, status=1)
    t.run(t.b, status=1)
    t.fail.unlink()
    t.run(t.b)
    assert t.runs() == 3


def together(t):
    """An equal check waits for the one that runs. Another one does not."""
    t.hold.touch()
    first = t.start(t.a)
    t.until(1)
    second = t.start(t.b)
    assert "waits" in second.stderr.readline()
    other = t.start(t.b, "explore", "scenario")
    t.until(2)
    t.hold.unlink()
    for process in (first, second, other):
        process.communicate(timeout=30)
        assert process.returncode == 0
    assert t.runs() == 2


def stopped(t):
    """One that is stopped leaves no pass, and the one that waits goes on. The
    keyboard's interrupt goes to all of a build, a kill to one process."""
    for end, all_of_it in ((signal.SIGINT, True), (signal.SIGTERM, False), (signal.SIGKILL, False)):
        t.ran.unlink(missing_ok=True)
        t.hold.touch()
        first = t.start(t.a)
        t.until(1)
        second = t.start(t.b)
        assert "waits" in second.stderr.readline()
        (os.killpg if all_of_it else os.kill)(first.pid, end)
        first.wait(timeout=30)
        assert first.returncode != 0
        t.until(2)
        pid = int(t.ran.read_text().split()[0])
        t.hold.unlink()
        if end != signal.SIGKILL:
            gone(pid)
        second.communicate(timeout=30)
        assert second.returncode == 0 and t.runs() == 2
        shutil.rmtree(t.env["GARDEN_PROGRAM_CACHE"])


def canceled(t):
    """A check ends with its build, whether it runs or waits for another. The
    shell between the two does not."""
    builds = [subprocess.Popen(["sleep", "60"]) for _ in range(2)]
    t.hold.touch()
    first = t.start(t.a, build=builds[0].pid)
    t.until(1)
    second = t.start(t.b, build=builds[1].pid)
    assert "waits" in second.stderr.readline()
    for build, check in zip(reversed(builds), (second, first)):
        assert check.poll() is None
        build.kill()  # not reaped yet, as by a busy parent
        check.wait(timeout=30)
        assert check.returncode == 128 + signal.SIGTERM, check.returncode
        build.wait()
    gone(int(t.ran.read_text()))
    for build in (builds[0].pid, 1):  # gone already
        t.start(t.a, build=build).wait(timeout=30)
    early = subprocess.run([sys.executable, "-B", "-c", EARLY, TOOL, str(os.getpid()), "./program", "check", "scenario"], cwd=t.a,
                           env=t.env, stdout=subprocess.PIPE, text=True, timeout=30)
    assert early.returncode == 128 + signal.SIGTERM, early.returncode
    gone(int(early.stdout))
    t.hold.unlink()
    t.ran.unlink(missing_ok=True)
    t.run(t.b)
    assert t.runs() == 1, "a canceled check left a pass or its lock"


def ignored(t):
    """A signal that the build was started to ignore ends nothing."""
    for end in (signal.SIGHUP, signal.SIGINT):
        before = signal.signal(end, signal.SIG_IGN)
        t.hold.touch()
        first = t.start(t.a, str(end))
        signal.signal(end, before)
        t.until(1)
        os.killpg(first.pid, end)
        time.sleep(0.2)
        t.hold.unlink()
        first.communicate(timeout=30)
        assert first.returncode == 0, first.returncode
        t.ran.unlink()


def edited(t):
    """A file that changes while the check runs gets no pass."""
    t.hold.touch()
    first = t.start(t.a)
    t.until(1)
    (t.a / "scenario").write_text("two")
    t.hold.unlink()
    first.communicate(timeout=30)
    assert first.returncode == 0
    t.run(t.a)
    t.run(t.b)
    assert t.runs() == 3
    # Nor does one that changes while its check waits for an equal one.
    t.hold.touch()
    first = t.start(t.a, "explore", "scenario")
    t.until(4)
    (t.b / "scenario").write_text("two")
    second = t.start(t.b, "explore", "scenario")
    assert "waits" in second.stderr.readline()
    (t.b / "scenario").write_text("three")
    t.hold.unlink()
    for process in (first, second):
        process.communicate(timeout=30)
        assert process.returncode == 0
    assert t.runs() == 5, "a pass of the files from before the wait"


if __name__ == "__main__":
    for end in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
        signal.signal(end, signal.SIG_DFL)  # a script's & ignores some, and a check would too
    for case in (reused, failed, together, stopped, canceled, ignored, edited):
        with tempfile.TemporaryDirectory() as tmp:
            case(Trees(Path(tmp)))
    print("check-once: ok")
