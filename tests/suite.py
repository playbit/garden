#!/usr/bin/env python3
"""Build and run a batch of G tests on one Garden that compiles them itself.

  python3 tests/suite.py image OUT.cpio
  python3 tests/suite.py run -n HOST/NAME|NAME [--tree DIR] [--report FILE] ROOT...

`image` makes the worker: tests/suite/suite.g with tools/compiler/batch.g's
compiler. An instance of it is a directory of host/firecracker/garden's, with
the line `gateway=0 first=1 -- /supervise /root`. NAME alone is one on this Mac.

`run` checks the roots with lang, refuses a test a plain worker cannot run, and
sends one job: the source, or the files that changed since the last job here,
and the names. The worker compiles what it has no binary for, runs each test
as a cell of its own and keeps the binaries. One watched start covers all of
it. If the connection is lost, the result is collected from the same cell over
the next one. No job is sent again once its start could have been taken.

Exit 0 if every test passed, 1 if one failed or was refused by the compiler,
and 2 if the run is incomplete: a start was refused, or an output or the
result did not arrive. 2 comes before 1.
"""
import argparse
import hashlib
import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile
import time
import traceback

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import programs  # noqa: E402

SUPERVISOR_MIB = 2048
LINE = "gateway=0 first=1 -- /supervise /root"
PUSH, START, CELLS, LOG = 10, 11, 5, 36
CELL, DONE, ERROR, BINARY, STARTED, LOG_DATA, COMPLETED, WAITING = 102, 107, 108, 110, 126, 127, 129, 200
WATCH, LIVE = 64, 256
PIECE = 0x100000 - 16
STATES = {"n": "not run", "p": "passed", "f": "failed", "u": "unknown"}


def native_build():
    loader = importlib.machinery.SourceFileLoader("native_build", str(ROOT / "tools/native-build.py"))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


native = native_build()


class Lost(Exception):
    """The connection ended."""


class Incomplete(Exception):
    """This run can go no further."""


def support(inputs):
    target, page, objects = ((inputs / name).read_bytes() for name in ("target.bin", "linker/runtime.bin", "guest/sdk"))
    return struct.pack("<34sBBIII56x", target, 1, 2, 0, len(page), len(objects)) + page + objects


def split(frames):
    """The frames of a source by path."""
    files, pos = {}, 0
    while pos < len(frames):
        name, body = struct.unpack_from("<II", frames, pos)
        end = pos + (8 + name + body + 7) // 8 * 8
        files[frames[pos + 8:pos + 8 + name]] = frames[pos:end]
        pos = end
    return files


def edit(old, new):
    """The frames that differ, or None if the two do not have the same files."""
    old, new = split(old), split(new)
    if list(old) != list(new):
        return None
    return b"".join(data for name, data in new.items() if old[name] != data)


def requirement(tree, root, deps):
    """Why a plain worker cannot run it, as in tests/run-batch.py, or None."""
    code, boot, writer = deps.splitlines()[0].split()
    if writer != "0":
        return "it keeps data in the instance's store"
    if re.search(r"^(prog|binary) ", deps, re.M):
        return "it starts other programs, which a worker without Source does not have"
    source = tree / Path(*root.split(".")[:-1]).with_suffix(".g")
    if re.search(r"^-- run: (fatal: |\(a fault record\)|bedrock: .*fault)", source.read_text(), re.M):
        return "its file expects a failure, and a pass here is exit 0"
    return None


class Link:
    """One connection to the worker's agent port, and what crossed it."""

    def __init__(self, instance, meter):
        host, _, name = instance.rpartition("/")
        command = ["ssh", "-o", "BatchMode=yes", "-o", "ServerAliveInterval=5", "--", host, f"garden host connect {name}"] if host \
            else [sys.executable, ROOT / "host/firecracker/garden", "host", "connect", name]
        self.meter = meter
        self.process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        meter["connections"] += 1

    def send(self, *records):
        """One write. Its answers are one round trip."""
        data = b"".join(struct.pack("<II", kind, len(payload)) + payload for kind, payload in records)
        try:
            self.process.stdin.write(data)
            self.process.stdin.flush()
        except OSError:
            raise Lost from None
        self.meter["sent"] += len(data)
        self.meter["round trips"] += 1

    def receive(self):
        while True:
            header = self.process.stdout.read(8)
            if len(header) < 8:
                raise Lost
            kind, size = struct.unpack("<II", header)
            data = self.process.stdout.read(size)
            if len(data) < size:
                raise Lost
            self.meter["received"] += 8 + size
            if kind != WAITING:
                return kind, data

    def answer(self, wanted):
        """The records of one answer, and its result."""
        rows = []
        while True:
            kind, data = self.receive()
            if kind == ERROR:
                raise Incomplete(f"the worker does not take record {struct.unpack_from('<I', data)[0]}")
            if kind == DONE:
                return rows, struct.unpack("<IIq", data)[2]
            if kind == wanted:
                rows.append(data)

    def close(self):
        if self.process.poll() is None:
            self.process.kill()
        self.process.wait()


class Run:
    """One batch, from its submission to its result."""

    def __init__(self, instance, connect=Link):
        self.instance, self.connect = instance, connect
        self.meter = dict.fromkeys(("sent", "received", "round trips", "connections"), 0)
        self.label = "suite/" + os.urandom(8).hex()
        self.link = self.target = self.code = None
        self.refused = False  # the worker said that it does not start this
        self.log = b""

    def submit(self, job, memory):
        """Send the job and its watched start. What is lost before the worker
        said STARTED may have started, so it is looked for and never resent."""
        digest = hashlib.sha256(job).digest()
        pieces = [(PUSH, struct.pack("<QQ", len(job), at) + job[at:at + PIECE]) for at in range(0, len(job), PIECE)]
        start = digest + struct.pack("<II", WATCH, memory) + self.label.encode().ljust(232, b"\0")
        self.link = self.connect(self.instance, self.meter)
        try:
            self.link.send(*pieces, (START, start))
            for number in range(len(pieces)):
                result = self.link.answer(BINARY)[1]
                if result != (0 if number == len(pieces) - 1 else 2):
                    self.refused = True
                    raise Incomplete(f"the job was refused with {result}")
            rows, result = self.link.answer(STARTED)
            if result < 0:
                self.refused = True
                raise Incomplete(f"the start was refused with {result}")
            self.target = rows[0]
        except Lost:
            self.link.close()
            self.link = None

    def find(self):
        """The cell of this batch. The worker's first cell logs the label of
        each batch it starts, and no other batch has this one's. Its log has 32
        lines, so a label that is not there says nothing."""
        self.link.send((CELLS, b""))
        first = [row for row in self.link.answer(CELL)[0] if row[40:232].split(b"\0")[0] == b"/root"]
        if first:
            self.link.send((LOG, first[0][:4] + bytes(4) + first[0][32:40]))
            page = b"".join(self.link.answer(LOG_DATA)[0])
            found = re.search(rf"suite: batch {self.label} (\d+) (\d+)\n".encode(), page)
            if found:
                self.target = struct.pack("<IIQ", int(found[1]), 0, int(found[2]))
                return
        raise Incomplete("the connection was lost at the start, and the worker does not name this batch: it may have run")

    def collect(self, patience=5):
        """Wait for the end and read the log. A lost connection is made again."""
        waited, watching = time.monotonic(), self.link is not None
        while True:
            try:
                if not self.link:
                    watching = False  # only the link of a start hears of its end
                    self.link = self.connect(self.instance, self.meter)
                    if not self.target:
                        self.find()
                elif watching and self.code is None:
                    kind, data = self.link.receive()
                    if kind == COMPLETED and data[:16] == self.target:
                        self.code = struct.unpack_from("<q", data, 16)[0]
                    else:
                        continue
                self.link.send((LOG, self.target))
                rows, result = self.link.answer(LOG_DATA)
                if result < 16:
                    raise Incomplete(f"the result is gone: {result}")
                page = b"".join(rows)
                status = struct.unpack_from("<q", page, 8)[0]
                waited = time.monotonic()
                if status == LIVE:
                    time.sleep(.2)
                    continue
                self.code, self.log = status, page[16:]
                self.link.close()
                return
            except Lost:
                self.link.close()
                self.link = None
                if time.monotonic() - waited > patience:
                    raise Incomplete("the connection was lost and cannot be made again") from None
                time.sleep(.2)

    def text(self):
        chunks = [self.log[at:at + 272] for at in range(0, len(self.log), 272)]
        lines = [c[12:12 + struct.unpack_from("<I", c, 8)[0]] for c in chunks]
        if any(struct.unpack_from("<I", c, 268)[0] for c in chunks):  # Bedrock's words, on a fault
            return b"".join(line.rstrip(b"\n") + b"\n" for line in lines).decode(errors="replace")
        return b"".join(line.removesuffix(b"\n") for line in lines).replace(b"\v", b"\n").decode(errors="replace")


def outcome(text, code, count, source, nonce):
    """What the supervisor's last lines say of each test, or None."""
    found = re.search(r"^suite: source (\w+) support (\w+) compiler (\w+) job (\w+)\nsuite: tests\n((?:\d+ [npfu] .*\n)*)suite: us (.*)\nsuite: end (\d)\n", text, re.M)
    # The result names its source and its job. A worker that booted again can
    # use the same cell and incarnation for another batch.
    if not found or found[1] != source.hex() or found[4] != nonce.hex() or int(found[7]) != code:
        return None
    rows = [line.split() for line in found[5].splitlines()]
    if [int(row[0]) for row in rows] != list(range(count)):
        return None
    words = found[6].split()
    times = {key: int(value) for key, value in zip(words[::2], words[1::2])}
    return [{"state": STATES[r[1]], "code": int(r[2]), "cell": r[3], "us": int(r[4]), "binary": r[5], "sha256": r[6], "others": int(r[7])} for r in rows], times, dict(zip(("source", "support", "compiler"), found.groups()))


def make_job(args, held, tree, roots, wants, whole):
    """The job, and the source it leaves on the worker."""
    base, source, objects = b"src/", native.frames(tree), support(args.inputs)
    changed = None if whole or not held else edit(held, source)
    body = source if changed is None else changed
    names = b"".join(want + struct.pack("<I", len(root)) + root.encode() for root, want in zip(roots, wants))
    header = struct.pack("<IIIIIIIII4x32s32s16s", 0 if held and not whole else len(objects), len(base), len(body), changed is None,
                         len(roots), args.workers, args.compile_seconds, int(args.wait * 1000), args.test_memory,
                         hashlib.sha256(base + source).digest(), hashlib.sha256(objects).digest(), os.urandom(16))
    return header + (b"" if held and not whole else objects) + (base + body if body else b"") + names, source


def run(args, connect=Link):
    began = time.monotonic()
    roots, state = args.root, args.state / (args.instance.replace("/", "-") + ".source")
    report = {"instance": args.instance, "tests": [{"root": root, "state": "not run"} for root in roots], "lost": None}
    if len(set(roots)) < len(roots) or len(roots) > 64:
        raise Incomplete("name each test once, and at most 64")
    with tempfile.TemporaryDirectory(prefix="suite-") as tmp:
        tree = programs.freeze(args.tree, Path(tmp) / "source")
        frozen = time.monotonic()
        checked = [argparse.Namespace(root=root) for root in roots]
        programs.check(checked, tree, Path(tmp))
        wants = []
        for program in checked:
            # The worker's compiler says what is wrong with one that lang refused.
            if program.want and (why := requirement(tree, program.root, program.want.decode())):
                raise Incomplete(f"{program.root}: {why}")
            wants.append(bytes.fromhex("".join(program.want.decode().split()[:2])) if program.want else bytes(64))
        prepared = time.monotonic()
        held = state.read_bytes() if state.exists() else None
        for whole in (False, True):
            job, source = make_job(args, held, tree, roots, wants, whole)
            batch = Run(args.instance, connect)
            try:
                batch.submit(job, args.memory)
                submitted = time.monotonic()
                batch.collect()
            except Incomplete as error:
                report["lost"] = str(error)
                break
            finally:
                if batch.link:
                    batch.link.close()
                for key, value in batch.meter.items():
                    report[key] = report.get(key, 0) + value
            said = batch.text()
            # It holds another source than thought. No test of this job has
            # started. After a new boot the words can be another job's.
            if batch.code != 2 or said != f"suite: base {job[104:120].hex()}" or whole:
                break
            held = None
    ended = time.monotonic()
    status, found = 2, None
    if not report["lost"]:
        found = outcome(said, batch.code, len(roots), hashlib.sha256(b"src/" + source).digest(), job[104:120])
        if found:
            status = batch.code
            for test, row in zip(report["tests"], found[0]):
                test.update(row)
            report["worker us"] = found[1]
            report |= found[2]
            state.parent.mkdir(parents=True, exist_ok=True)
            state.write_bytes(source)
        else:
            report["lost"] = "the supervisor ended without a result: " + {-1: "stopped", -2: "faulted"}.get(batch.code, f"exit {batch.code}")
            for test in report["tests"]:
                test["state"] = "unknown"
        report["said"] = said
        report["target"] = batch.target and "%d:%d" % struct.unpack("<IxxxxQ", batch.target)
        report["seconds"] = {"freeze": round(frozen - began, 3), "check": round(prepared - frozen, 3), "submit": round(submitted - prepared, 3), "result": round(ended - submitted, 3)}
    elif not batch.refused:
        for test in report["tests"]:
            test["state"] = "unknown"
    report |= {"status": status, "total": round(time.monotonic() - began, 3), "job": len(job)}
    return report


def show(report):
    for test in report["tests"]:
        others = test.get("others")
        print(f"{test['state']:8} {test['root']}" + (f", and {others} cells it started, which nobody judged" if others else ""))
    if report["status"] and report.get("said"):
        print("\n".join("  | " + line for line in report["said"].split("suite: source ")[0].splitlines()))
    counts = {}
    for test in report["tests"]:
        counts[test["state"]] = counts.get(test["state"], 0) + 1
    print(f"{'INCOMPLETE' if report['status'] == 2 else 'complete'} on {report['instance']}: " + ", ".join(f"{n} {s}" for s, n in counts.items())
          + f" in {report['total']} s" + (f". {report['lost']}" if report["lost"] else ""))


def image(out):
    """The worker's boot archive. Its programs are compiled as any other."""
    with tempfile.TemporaryDirectory(prefix="suite-") as tmp:
        tmp = Path(tmp)
        tree = programs.freeze(ROOT / "src", tmp / "source")
        for path in (ROOT / "tools/compiler/batch.g", ROOT / "tests/suite/suite.g"):
            (tree / path.name).write_bytes(path.read_bytes())
        status = native.main(["--tree", str(tree), "--inputs", str(ROOT / "_build/native"), "--out", str(tmp / "bin"), "--jobs", "2",
                              "suite.root", "suite.supervise"])
        if status:
            raise SystemExit(status)
        listing = tmp / "list"
        listing.write_text("dir /dev 0755 0 0\nnod /dev/console 0600 0 0 c 5 1\ndir /proc 0755 0 0\n"
                           f"file /cell {ROOT}/_build/cell-launcher 0755 0 0\nfile /init {ROOT}/_build/bedrock 0755 0 0\n"
                           f"file /supervise {tmp}/bin/suite.supervise.bin 0644 0 0\nfile /root {tmp}/bin/suite.root.bin 0644 0 0\n")
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_bytes(subprocess.run([ROOT / "_build/linux/gen_init_cpio", "-t", "0", listing], capture_output=True, check=True).stdout)


def options(words):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    verbs = parser.add_subparsers(dest="verb", required=True)
    verbs.add_parser("image").add_argument("out", type=Path)
    batch = verbs.add_parser("run")
    batch.add_argument("-n", "--instance", required=True)
    batch.add_argument("--tree", type=Path, default=ROOT / "src")
    batch.add_argument("--inputs", type=Path, default=ROOT / "_build/native")
    batch.add_argument("--state", type=Path, default=ROOT / "_build/suite", help="where the source each worker holds is remembered")
    batch.add_argument("--workers", type=int, default=1, help="programs compiled at once, 1 to 16")
    batch.add_argument("--memory", type=int, default=SUPERVISOR_MIB, help="MiB the supervisor and its compilers may use")
    batch.add_argument("--test-memory", type=int, default=256, help="MiB one test may use")
    batch.add_argument("--compile-seconds", type=int, default=120)
    batch.add_argument("--wait", type=float, default=60, help="seconds one test may take")
    batch.add_argument("--report", type=Path, help="write the result here as JSON")
    batch.add_argument("root", nargs="+")
    return parser.parse_args(words)


def main(words=None):
    args = options(words)
    if args.verb == "image":
        return image(args.out)
    try:
        report = run(args)
    except Exception as error:  # 1 is for a test that failed
        if not isinstance(error, Incomplete):
            traceback.print_exc()
        print(f"suite: nothing ran: {error}" if isinstance(error, Incomplete) else "suite: the client failed", file=sys.stderr)
        return 2
    show(report)
    if args.report:
        args.report.write_text(json.dumps(report, indent=1) + "\n")
    return report["status"]


if __name__ == "__main__":
    sys.exit(main())
