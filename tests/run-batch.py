#!/usr/bin/env python3
"""Run built G tests as cells of a Garden that runs already, here or on another
machine, and report how each cell ended.

python3 tests/run-batch.py -n INSTANCE [--wait SECONDS] [--report FILE] ROOT=BINARY...

INSTANCE is what `garden boot -n` takes: `dev`, or `studio/dev` over ssh. The
pairs are tools/programs.py's, which builds them:

  python3 tools/programs.py tests.math.main=tests/math.g.bin
  python3 tests/run-batch.py -n studio/dev tests.math.main=_build/tests/math.g.bin

This uploads those bytes and starts them by their hash. It asks the instance
for no source and no build, so a worker with init and a gateway is enough.

A test passes if its own cell exits 0 and printed the `-- run:` lines of its
file under --tree, in order and nothing else. If the file has none, exit 0 is
enough. The exit code comes from the gateway's completion of that exact cell,
the text from the console between Bedrock's lines about it.

Exit 0 if every test passed, 1 if one failed and 2 if the run is incomplete: a
connection was lost, a start was refused or an output did not arrive. No test
is started twice. The end of the VM says nothing here. The uploaded binaries
stay in the instance's cache, unpinned, for `garden collect` to delete.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
ONE_WRITER = 1  # SYS_BINARY_ONE_WRITER, cell/sys.h
CONSOLE_LINES = 20000
SLOTS = {"<us>": r"\d+", "<ms>": r"\d+", "<ns>": r"\d+", "<ticks>": r"\d+", "<n>": r"\d+",
         "<n.n>": r"\d+\.\d", "<n.nn>": r"\d+\.\d{2}"}  # as in tests/compiler/suite.py


class Incomplete(Exception):
    """This run can go no further."""


class Refused(Incomplete):
    """The instance answered and will not do it."""


class Garden:
    """`garden mcp`, which keeps one connection for all requests and says of a
    start whether its end is known."""

    def __init__(self, instance):
        self.instance, self.count = instance, 0
        self.process = subprocess.Popen([ROOT / "_build/garden", "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def call(self, tool, **arguments):
        self.count += 1
        request = {"jsonrpc": "2.0", "id": self.count, "method": "tools/call",
                   "params": {"name": "garden_" + tool, "arguments": {"instance": self.instance, **arguments}}}
        try:
            self.process.stdin.write(json.dumps(request) + "\n")
            self.process.stdin.flush()
            answer = json.loads(self.process.stdout.readline())
        except (OSError, ValueError):
            raise Incomplete("garden mcp ended") from None
        if "error" in answer:
            raise Incomplete(answer["error"]["message"])
        result = answer["result"]
        text = "\n".join(part.get("text", "") for part in result["content"])
        if result.get("isError"):
            raise (Refused if "refused" in text else Incomplete)(text)
        return result.get("structuredContent"), text

    def close(self):
        try:
            self.process.communicate(timeout=30)
        except (OSError, subprocess.TimeoutExpired):
            self.process.kill()


class Test:
    def __init__(self, pair, tree, run):
        self.root, _, path = pair.partition("=")
        self.path = Path(path).resolve()
        self.image = self.path.read_bytes()
        self.hash = hashlib.sha256(self.image).hexdigest()
        self.label = f"test-{run}/{self.root}"
        source = tree / Path(*self.root.split(".")[:-1]).with_suffix(".g")
        said = re.findall(r"^-- run: (.*)$", source.read_text(), re.M)
        self.faults = any(re.match(r"fatal: |\(a fault record\)|bedrock: .*fault", line) for line in said)
        self.expected = [line for line in said if not line.startswith("bedrock: ")]
        self.state, self.why, self.output, self.cell, self.end, self.seconds = "not run", "", None, None, None, None

    def refusal(self):
        """What a plain worker cannot give it, or None."""
        if int.from_bytes(self.image[4:8], "little") & ONE_WRITER:
            return "it keeps data in the instance's store"
        if self.faults:
            return "its file expects a failure, and a pass here is exit 0"
        deps = self.path.with_suffix(".deps").read_text()
        if re.search(r"^(prog|binary) ", deps, re.M):
            return "it starts other programs, which a worker without Source does not have"
        return None

    def run(self, garden, held, wait):
        sent = 0
        if self.hash not in held:
            garden.call("push", binary=str(self.path))
            held.add(self.hash)
            sent = len(self.image)
        began = time.monotonic()
        self.state, self.why = "unknown", "its start was sent and not answered"
        try:
            end, _ = garden.call("start", hash=self.hash, label=self.label, wait=wait)
        except Refused as error:
            self.state, self.why = "not run", str(error)
            return sent
        self.cell, self.seconds = end["cell"], round(time.monotonic() - began, 3)
        if "code" in end:
            self.state, self.why = ("passed" if end["code"] == 0 else "failed"), end["how"]
        elif self.seconds >= wait:
            gone, said = garden.call("stop", cell=end["cell"], incarnation=end["incarnation"])
            self.state, self.why = "failed", f"still running after {wait:g} s: {said}"
            if not gone["observedGone"]:
                raise Incomplete(said)
        else:
            self.why = f"the connection was lost while it ran, and cell {self.cell} may still run"
            raise Incomplete(self.why)
        garden.call("unpin", name="app/" + self.label)  # there is room for 64
        return sent

    def judge(self):
        """Compare the output of a cell that has ended. Bedrock's lines about
        cells it spawned come in any order."""
        if self.state != "passed" or not self.expected:
            return
        lines = [line for line in self.output if not line.startswith("bedrock: ")]
        pattern = re.escape("\n".join(self.expected))
        for slot, digits in SLOTS.items():
            pattern = pattern.replace(re.escape(slot), digits)
        if not re.fullmatch(pattern, "\n".join(lines)):
            self.state, self.why = "failed", "exited with 0, but its output is not what its file says"


def outputs(garden, tests):
    """Cut each cell's part out of the console. Its last line comes from
    Bedrock after all the cell printed, and the console may be a little late."""
    waiting = [t for t in tests if t.state in ("passed", "failed")]
    for _ in range(20):
        if not waiting:
            return
        console = garden.call("console", lines=CONSOLE_LINES)[1]
        for test in waiting:
            cell = f"bedrock: cell {test.cell}: "
            found = re.search(rf"^{cell}{re.escape(test.label)}, .*\n((?:.*\n)*?)(.*){cell}((?:exit |fault: |stopped|terminated: |ended at ).*(?:\n  .*)*)",
                              console + "\n", re.M)
            if found:
                test.output = (found[1] + (found[2] + "\n" if found[2] else "")).splitlines()
                test.end = cell + found[3]
        waiting = [t for t in waiting if t.output is None]
        if waiting:
            time.sleep(.25)
    raise Incomplete("the console lacks the output of " + ", ".join(t.root for t in waiting))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("-n", "--instance", required=True)
    parser.add_argument("--tree", type=Path, default=ROOT / "src")
    parser.add_argument("--wait", type=float, default=60, help="seconds one test may take")
    parser.add_argument("--report", type=Path, help="write all results here as JSON")
    parser.add_argument("test", nargs="+", metavar="ROOT=BINARY")
    args = parser.parse_args()
    began, run = time.monotonic(), f"{time.time_ns():x}"
    tests = [Test(pair, args.tree, run) for pair in args.test]
    for test in tests:
        if why := test.refusal():
            parser.error(f"{test.root}: {why}")
    if len({test.root for test in tests}) < len(tests):
        parser.error("a test is named twice")
    lost, garden, held, sent = None, Garden(args.instance), set(), 0
    try:
        held = {b["hash"] for b in garden.call("binaries")[0]["binaries"]}
        for test in tests:
            sent += test.run(garden, held, args.wait)
    except Incomplete as error:
        lost = str(error)
    try:
        outputs(garden, tests)
    except Incomplete as error:
        lost = lost or str(error)
    garden.close()
    for test in tests:
        if test.output is not None:
            test.judge()
        elif test.state == "passed":
            test.state, test.why = "unknown", "exited with 0, and its output did not arrive"
        print(f"{test.state:8} {test.root}" + (f": {test.why}" if test.why and test.state != "passed" else ""))
        if test.state != "passed" and test.output is not None:
            print("\n".join("  | " + line for line in [*test.output, *test.end.splitlines()]))
    counts = {state: sum(t.state == state for t in tests) for state in ("passed", "failed", "unknown", "not run")}
    status = 2 if lost or counts["unknown"] or counts["not run"] else 1 if counts["failed"] else 0
    seconds = round(time.monotonic() - began, 3)
    print(f"{'INCOMPLETE' if status == 2 else 'complete'} on {args.instance}: " + ", ".join(f"{n} {s}" for s, n in counts.items() if n)
          + f" in {seconds} s" + (f". {lost}" if lost else ""))
    if args.report:
        args.report.write_text(json.dumps({
            "instance": args.instance, "status": status, "lost": lost, "seconds": seconds, "uploaded": sent,
            "tests": [{"root": t.root, "sha256": t.hash, "state": t.state, "why": t.why, "output": t.output,
                       "seconds": t.seconds} for t in tests]}, indent=1) + "\n")
    return status


if __name__ == "__main__":
    sys.exit(main())
