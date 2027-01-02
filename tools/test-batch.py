#!/usr/bin/env python3
"""Compile and run G tests on a Garden that is set up for them, here or elsewhere.

  python3 tools/test-batch.py run -n HOST TEST...    a batch, such as math names tree
  python3 tools/test-batch.py run -n HOST --all      every test that a plain worker can run
  python3 tools/test-batch.py list                   which those are, and why the others are not
  python3 tools/test-batch.py up -n HOST             put workers of this checkout's toolchain there
  python3 tools/test-batch.py down -n HOST           end them and delete what `up` and `run` left there

HOST is an ssh destination with python3, or `local` for this Mac. Run `gmake`
first. `up` also needs `gmake firecracker`, and its workers then serve every
checkout with the same compiler, Bedrock and runtime. A checkout with others
is told so and nothing of it runs there: it needs an `up` of its own.

A batch is one job: the tracked G files under src as they are in this
checkout, or what differs from the source the worker holds, and the names of
the tests. Nothing else leaves this Mac, and a G file that git does not track
stops the run. The worker compiles what it has no program for, runs each test
once as a cell of its own and compares what it printed with the `-- run: `
lines of its file. Batches wait for a free worker and share its programs.

If the connection is lost the result is collected from the same cell over the
next one. No job is sent again once its start could have been taken. Ctrl-C
stops the batch there.

Exit 0 if every test passed, 1 if one failed or was refused by the compiler,
and 2 if that is not known for all: the run could not start, or an output or
the result did not arrive. 2 comes before 1.

A test is judged by its own cell. A cell it starts can fail unseen, so a pass
says nothing of those. The result has an estimate of how many there were.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import re
import resource
import select
import shlex
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import time
import traceback

import programs

ROOT = Path(__file__).resolve().parents[1]
KERNEL = ROOT / "_build/linux-firecracker/Image"
STATE = Path("~/Library/Caches/garden-tests").expanduser()
PLACE = "garden-tests"  # under the home directory of a host
LINE = "gateway=0 first=1 -- /supervise /root"
TESTS_MAX = 96   # test_batch.g
TREE_MAX = 16 << 20
OTHERS_MIB = 128  # of a worker's memory, for Linux, Bedrock and its first cell
PUSH, START, STOP, CELLS, LOG = 10, 11, 4, 5, 36  # cell/agent.h
CELL, DONE, ERROR, BINARY, STARTED, LOG_DATA, COMPLETED, WAITING = 102, 107, 108, 110, 126, 127, 129, 200
WATCH, LIVE = 64, 256
E_BUSY, E_NO_BINARY = -7, -32
PIECE = 0x100000 - 16
WORKER_ROOTS = "test_batch.root", "test_batch.supervise"
NAMED = '-- What tools/test-batch.py made this worker of.\nconst DIGEST str = "{}"\n'
ASK_SECONDS = 15     # without a word from a worker that runs a batch
ANSWER_SECONDS = 60  # for any answer
PATIENCE = 20        # with a connection that is lost
STATES = {"n": "not run", "p": "passed", "f": "failed", "u": "unknown"}

# What the rules of requirement() cannot tell. A new test that belongs here is
# refused at its start or fails until somebody adds it.
OTHERS = "cells that it starts print part of what its file says, and a test is judged by its own cell's log"
UNDECLARED = "it prints more than its file says"
ELSEWHERE = {f"tests.{name}.main": why for why, names in {
    OTHERS: "home_link ping",
    UNDECLARED: "scene_late spawn_bench",
    "it takes more than ten minutes on one vCPU": "pair_middle",
}.items() for name in names.split()}


def native_build():
    loader = importlib.machinery.SourceFileLoader("native_build", str(ROOT / "tools/native-build.py"))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


native = native_build()


class Lost(Exception):
    """The connection ended."""


class Busy(Exception):
    """Another client's job is on its way or running. This one had no effect."""


class Incomplete(Exception):
    """This run can go no further."""


def worker_source(copy):
    """The source of a worker's two programs, without their toolchain's name."""
    programs.freeze(ROOT / "src", copy)
    # lang refuses a tree for a syntax error anywhere in it, and a test with
    # one is for the worker to refuse.
    shutil.rmtree(copy / "tests")
    return add_worker(copy)


def add_worker(tree):
    for name in ("batch.g", "test_batch.g"):
        shutil.copyfile(ROOT / "tools/compiler" / name, tree / name)
    (tree / "toolchain.g").write_text(NAMED.format(""))
    return tree


def toolchain(tree=None, deps=None):
    """All but the tests' own source that decides what a batch says: the
    compiler, what it links, the system below and the supervisor. The worker's
    programs are compiled from this checkout's source, which may be newer than
    the compiler that does it. So their code hashes are in the name. deps is
    what lang said of them in tree, if it was asked."""
    with tempfile.TemporaryDirectory(prefix="test-batch-") as tmp:
        try:
            digest = hashlib.sha256(programs.toolchain(ROOT / "_build/native"))
            for path in (ROOT / "_build/bedrock", ROOT / "_build/cell-launcher", *kernel_inputs()):
                digest.update(hashlib.sha256(path.read_bytes()).digest())
            tree = tree or worker_source(Path(tmp) / "source")
            deps = deps or check(tree, Path(tmp), WORKER_ROOTS)
            if None in deps:
                said = programs.check([argparse.Namespace(root=root) for root in WORKER_ROOTS], tree, Path(tmp))
                raise Incomplete("no toolchain, as lang refuses this checkout's source:\n" + "\n".join(said))
        except (programs.Failure, OSError) as error:
            raise Incomplete(f"no toolchain: {error}. Run gmake") from None
    digest.update(" ".join(said.split()[0] for said in deps).encode())
    return digest.hexdigest()


def kernel_inputs():
    return sorted(p for p in (ROOT / "linux").rglob("*") if p.is_file())


# ---- The source and its tests ----

# What the build writes under src: two digests, which are sent, and what the C
# binaries need, which lang reads here and native-build.py's frames leave out.
PLATFORM = re.compile(rb'const BEDROCK str = "[0-9a-f]{64}"\nconst SOURCE str = "[0-9a-f]{64}"\n')


def generated(name, path):
    return name == "sys/platform.g" and bool(PLATFORM.fullmatch(path.read_bytes())) or bool(re.fullmatch(r"c/\w+\.binary\.g", name))


def snapshot(tree, copy):
    """A copy of the tree's G files, if git tracks all that it did not build."""
    def git(*words):
        said = subprocess.run(["git", "-C", tree, *words], capture_output=True)
        if said.returncode:
            raise Incomplete(f"{tree} is not in a git checkout, so what may be sent is not known")
        return [os.fsdecode(name) for name in said.stdout.split(b"\0") if name]
    tracked = {line.partition("\t")[2] for line in git("ls-files", "-z", "-s", "--", ".") if line.startswith("100")}
    programs.freeze(tree, copy)
    for path in copy.rglob("*.g"):
        name = str(path.relative_to(copy))
        if (tree / name).resolve() != tree / name or name not in tracked and not generated(name, path):
            raise Incomplete(f"{tree / name} is not a file that git tracks. To send it, git add it first")
    return copy


def split(source):
    """Where each file of a source is, by path and bytes."""
    files, pos = {}, source.index(b"/") + 1
    while pos < len(source):
        name, body = struct.unpack_from("<II", source, pos)
        end = pos + (8 + name + body + 7) // 8 * 8
        files[source[pos:end]] = pos
        pos = end
    return files


def changes(old, new):
    """The new source as pieces of the old one and what is new, for test_batch.g."""
    held, rows = split(old) if old else {}, [[0, 0, bytearray()]]
    start = new.index(b"/") + 1
    for data, at in ((new[:start], 0 if old else -1), *((data, held.get(data, -1)) for data in split(new))):
        last = rows[-1]
        if at < 0:
            last[2] += data
        elif not last[2] and last[0] + last[1] == at:
            last[1] += len(data)
        else:
            rows.append([at, len(data), bytearray()])
    return b"".join(struct.pack("<III", at, size, len(more)) + more for at, size, more in rows)


def file_of(tree, root):
    return tree / Path(*root.split(".")[:-1]).with_suffix(".g")


def text_of(tree, root):
    file = file_of(tree, root)
    return file.read_text() if file.is_file() else ""


def requirement(tree, root, deps):
    """Why a plain worker cannot run it, or None."""
    if root in ELSEWHERE:
        return ELSEWHERE[root]
    code, boot, writer = deps.splitlines()[0].split()
    if writer != "0":
        return "it keeps data in the instance's store"
    kinds = {line.split()[0] for line in deps.splitlines()[1:]}
    if kinds & {"prog", "binary"}:
        return "it starts other programs, which a worker without Source does not have"
    if kinds:
        return f"it needs a {' and a '.join(sorted(kinds))} that the worker does not have"
    said = re.findall(r"^-- run: (.*)$", text_of(tree, root), re.M)
    if not said:
        return "its file does not say what it prints"
    if any(re.match(r"fatal: |\(a fault record\)|bedrock: .*fault", line) for line in said):
        return "its file expects a failure, and a pass here is exit 0"
    if sum(len(line) // 256 + 1 for line in said) > 32:
        return "it prints more than the 32 lines that a cell's log keeps"
    return None


def blobs(tree, rows):
    """Which of (root, deps) have blob constants. Only init and Source can give
    a program those. lang takes 0.1 s of CPU for each, so what it said of a
    program is kept under its code hash."""
    path = STATE / "blobs.json"
    try:
        known = json.loads(path.read_text())
    except (OSError, ValueError):
        known = {}
    asked = {deps.split()[0]: root for root, deps in rows if deps.split()[0] not in known}

    def ask(root):
        done = subprocess.run([programs.LANG, "assets", tree, root], capture_output=True, text=True)
        if done.returncode:
            raise Incomplete(f"lang does not say which blobs {root} needs: {done.stderr.strip()}")
        return bool(done.stdout.strip())

    if asked:
        with ThreadPoolExecutor(4) as pool:
            known |= zip(asked, pool.map(ask, asked.values()))
        write(path, json.dumps(known).encode())
    return {root for root, deps in rows if known[deps.split()[0]]}


def excluded(tree, rows):
    """Why each test that a plain worker cannot run is not for one. rows are
    roots with what lang said of them. The worker's compiler says what is
    wrong with one that lang refused."""
    why = {root: said for root, deps in rows if deps and (said := requirement(tree, root, deps))}
    needy = blobs(tree, [(root, deps) for root, deps in rows if deps and root not in why])
    return why | {root: "it needs blobs, such as fonts, that the worker does not have" for root in needy}


def write(path, data):
    """Whole or not at all. Only a cache, so one that cannot be written is left."""
    try:
        path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        part = path.with_name(f"{path.name}.{os.getpid()}")
        part.write_bytes(data)
        part.replace(path)
    except OSError as error:
        print(f"test-batch: {path} is not kept: {error}", file=sys.stderr)


def candidates(tree):
    """Every test with a main that takes nothing."""
    found = []
    for path in sorted((tree / "tests").rglob("*.g")):
        if not path.name.endswith(".binary.g") and re.search(r"^fn main\s*(->[^=]*)?=", path.read_text(), re.M):
            found.append(".".join((*path.relative_to(tree).with_suffix("").parts, "main")))
    return found


def named(tree, root):
    """Whether its file has such a function. What is wrong with one that lang
    refused is for the worker's compiler to say, but no test is none that failed."""
    file = file_of(tree, root)
    return file.is_file() and bool(re.search(rf"^fn {re.escape(root.rpartition('.')[2])}\b", file.read_text(), re.M))


def check(tree, tmp, roots):
    """What lang says of each, in the order of the roots. None where it refused."""
    checked = [argparse.Namespace(root=root) for root in roots]
    programs.check(checked, tree, tmp)
    return [program.want and program.want.decode() for program in checked]


# ---- The worker ----

def support():
    inputs = ROOT / "_build/native"
    target, page, objects = ((inputs / name).read_bytes() for name in ("target.bin", "linker/runtime.bin", "guest/sdk"))
    return struct.pack("<34sBBIII56x", target, 1, 2, 0, len(page), len(objects)) + page + objects


def remote(host, command):
    """The words that run a shell command there."""
    if host == "local":
        return ["sh", "-c", f"cd && {command}"]
    return [*shlex.split(os.environ.get("GARDEN_TEST_SSH", "ssh")), "-o", "BatchMode=yes", "-o", "ServerAliveInterval=5",
            "-o", "ServerAliveCountMax=3", "--", host, command]


def shell(host, command, **options):
    return subprocess.run(remote(host, command), **options)


def home(chain):
    return f"{PLACE}/{chain[:12]}"


class Link:
    """One connection to a worker's agent port, and what crossed it. With no
    name it waits for one that is free and keeps it while it lasts, last is
    the one to take if no other is."""

    def __init__(self, place, meter, name=None, wait=0, last=""):
        host, chain = place
        self.meter = meter
        began = time.monotonic()
        # Ctrl-C is for this process, which then stops the batch over this link.
        self.process = subprocess.Popen(remote(host, f"[ -x {home(chain)}/worker ] || exit 127; exec {home(chain)}/worker " + (f"connect {name}" if name else f"lease {wait} {last}")),
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=None if not name else subprocess.DEVNULL, bufsize=0,
                                        start_new_session=True)
        os.set_blocking(self.process.stdin.fileno(), False)
        meter["connections"] += 1
        self.name = name
        if not name:
            said = self.process.stdout.readline().split()
            if len(said) != 4:
                self.close()
                raise Incomplete({75: f"no worker was free within {wait} s",
                                  127: f"{host} has no worker of this checkout's toolchain, {chain[:12]}: run `up` there"}
                                 .get(self.process.returncode, f"{host} gave no worker, status {self.process.returncode}"))
            self.name, self.cpus, self.memory = said[0].decode(), int(said[1]), int(said[2])
            meter["queued"] += float(said[3])
            meter["connecting"] = time.monotonic() - began - float(said[3])

    def send(self, *records):
        """One write. Its answers are one round trip."""
        data = b"".join(struct.pack("<II", kind, len(payload)) + payload for kind, payload in records)
        try:
            left = memoryview(data)
            while left:
                if not select.select([], [self.process.stdin], [], ANSWER_SECONDS)[1]:
                    raise Lost
                left = left[self.process.stdin.write(left) or 0:]
        except OSError:
            raise Lost from None
        self.meter["sent"] += len(data)
        self.meter["round trips"] += 1

    def quiet(self, seconds):
        return not select.select([self.process.stdout], [], [], seconds)[0]

    def read(self, size):
        """A worker that answers nothing for so long is as good as gone."""
        data = b""
        while len(data) < size:
            more = b"" if self.quiet(ANSWER_SECONDS) else self.process.stdout.read(size - len(data))
            if not more:
                raise Lost
            data += more
        return data

    def receive(self):
        while True:
            kind, size = struct.unpack("<II", self.read(8))
            data = self.read(size)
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
        """A client that leaves ends its own ssh. The worker goes on."""
        try:
            self.process.stdin.close()
        except OSError:
            pass
        try:
            self.process.wait(1)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
        self.process.stdout.close()


class Batch:
    """One job, from its submission to its result."""

    def __init__(self, place, link, meter, connect=Link):
        self.place, self.link, self.meter, self.connect = place, link, meter, connect
        self.name = link.name
        self.label = "batch/" + os.urandom(8).hex()
        self.target = self.code = None
        self.sent = False  # the worker may have the start
        self.log = b""

    def submit(self, job, memory):
        """Send the job and its watched start. What is lost once the start is
        on its way may have started, so it is looked for and never sent again."""
        pieces = [(PUSH, struct.pack("<QQ", len(job), at) + job[at:at + PIECE]) for at in range(0, len(job), PIECE)]
        start = (START, hashlib.sha256(job).digest() + struct.pack("<II", WATCH, memory) + self.label.encode().ljust(232, b"\0"))
        waits = 0
        try:
            # The first piece of a large job asks whether there is room for it.
            for group in (pieces[:1], pieces[1:] + [start]) if len(pieces) > 1 else (pieces + [start],):
                self.sent = group[-1] is start
                self.link.send(*group)
                for kind, payload in group[:-1] if self.sent else group:
                    waits += 1
                    result = self.link.answer(BINARY)[1]
                    if result == E_BUSY or self.sent and waits == 1 and result < 0:
                        if self.sent:
                            self.link.answer(STARTED)
                            self.sent = False
                        raise Busy
                    if result != (0 if waits == len(pieces) else 2):
                        self.sent = False
                        raise Incomplete(f"the job was refused with {result}")
            rows, result = self.link.answer(STARTED)
            if result in (E_BUSY, E_NO_BINARY):
                self.sent = False
                raise Busy
            if result < 0:
                self.sent = False
                raise Incomplete(f"the start was refused with {result}")
            self.target = rows[0]
        except Lost:
            self.link.close()
            self.link = None
            if not self.sent:
                raise Incomplete("the connection was lost before the batch was sent") from None

    def find(self):
        """The cell of this batch. The worker's first cell logs the label of
        each batch it starts, and no other batch has this one's. Its log has 32
        lines, so a label that is not there says nothing."""
        self.link.send((CELLS, b""))
        first = [row for row in self.link.answer(CELL)[0] if row[40:232].split(b"\0")[0] == b"/root"]
        if first:
            self.link.send((LOG, first[0][:4] + bytes(4) + first[0][32:40]))
            page = b"".join(self.link.answer(LOG_DATA)[0])
            found = re.search(rf"batch: started {self.label} (\d+) (\d+)\n".encode(), page)
            if found:
                self.target = struct.pack("<IIQ", int(found[1]), 0, int(found[2]))
                return
        raise Incomplete("the connection was lost at the start, and the worker does not name this batch: it may have run")

    def collect(self):
        """Wait for the end and read the log. A lost connection is made again,
        with patience from its loss on. A quiet worker is asked now and then,
        so that one that hangs does not hold its client for ever."""
        lost, watching = None, self.link is not None
        while True:
            try:
                if not self.link:
                    watching = False  # only the link of a start hears of its end
                    self.link = self.connect(self.place, self.meter, self.name)
                    if not self.target:
                        self.find()
                elif watching and self.code is None and not self.link.quiet(ASK_SECONDS):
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
                lost = None
                if status == LIVE:
                    if not watching:
                        time.sleep(.2)
                    continue
                self.code, self.log = status, page[16:]
                return
            except Lost:
                self.link.close()
                self.link = None
                lost = lost or time.monotonic()
                if time.monotonic() - lost > PATIENCE:
                    raise Incomplete("the connection was lost and cannot be made again") from None
                time.sleep(.5)

    def stop(self):
        """End the batch of a person who gave up. True if the worker did."""
        try:
            # What the interrupt cut short may be half read.
            if self.link:
                self.link.close()
            self.link = self.connect(self.place, self.meter, self.name)
            # A worker that booted again can have another's batch in that cell.
            self.find()
            self.link.send((STOP, self.target))
            return self.link.answer(None)[1] == 0
        except (Lost, Incomplete):
            return False

    def text(self):
        chunks = [self.log[at:at + 272] for at in range(0, len(self.log), 272)]
        lines = [c[12:12 + struct.unpack_from("<I", c, 8)[0]] for c in chunks]
        if any(struct.unpack_from("<I", c, 268)[0] for c in chunks):  # Bedrock's words, on a fault
            return b"".join(line.rstrip(b"\n") + b"\n" for line in lines).decode(errors="replace")
        return b"".join(line.removesuffix(b"\n") for line in lines).replace(b"\v", b"\n").decode(errors="replace")


# ---- A run ----

def outcome(text, code, count, want, nonce):
    """What the supervisor's last lines say of each test, or None."""
    found = re.search(r"^batch: source (\w+) support (\w+) toolchain (\w+) compiler (\w+) job (\w+)\nbatch: tests\n"
                      r"((?:\d+ [npfu] .*\n)*)batch: us (.*)\nbatch: end (\d)\n", text, re.M)
    # The result names its source and its job. A worker that booted again can
    # use the same cell and incarnation for another batch.
    if not found or (found[1], found[2], found[3]) != want or found[5] != nonce.hex() or int(found[8]) != code:
        return None
    rows = [line.split() for line in found[6].splitlines()]
    if [int(row[0]) for row in rows] != list(range(count)):
        return None
    words = found[7].split()
    times = {key: int(value) for key, value in zip(words[::2], words[1::2])}
    return [{"state": STATES[r[1]], "code": int(r[2]), "cell": r[3], "us": int(r[4]), "program": r[5], "sha256": r[6], "others": int(r[7])} for r in rows], times, found[4]


class Held:
    """The source that a worker held when somebody on this Mac last sent all of
    it. It is only a guess: the worker checks it by its digest."""

    def __init__(self, state, place, name):
        host, chain = place
        self.path = state / (re.sub(r"[^\w.-]", "-", host) + f".{chain[:12]}.{name}")

    def read(self):
        try:
            return self.path.read_bytes()
        except OSError:
            return None

    def write(self, source):
        write(self.path, source)


def make_job(args, chain, link, source, base, objects, tests):
    """A job for this worker. base is a source it holds, or None."""
    names = b"".join(want + struct.pack("<I", len(root)) + root.encode() for root, want in tests)
    body = changes(base, source)
    header = struct.pack("<10I32s32s32s16s64s", len(objects), source.index(b"/") + 1, len(body), len(source), len(tests), link.cpus,
                         args.compile_seconds, int(args.wait * 1000), args.test_memory, base is None,
                         hashlib.sha256(base).digest() if base else bytes(32), hashlib.sha256(source).digest(),
                         hashlib.sha256(support()).digest(), os.urandom(16), chain.encode())
    return header + objects + body + names


def submit(args, place, source, tests, report, connect):
    """Have a free worker run the tests once. Returns what is known of them."""
    chain, objects, meter = place[1], support(), report["link"]
    end, last = time.monotonic() + args.queue, ""
    while True:
        link = connect(place, meter, wait=max(1, int(end - time.monotonic())), last=last)
        held = Held(args.state, place, link.name)
        base = held.read()
        whole = base is None
        body = None
        while True:
            # A source that has grown far from the held one becomes the next.
            if base and len(changes(base, source)) > len(source) // 4:
                base, whole = None, True
            job = make_job(args, chain, link, source, base, objects if whole else b"", tests)
            nonce = job[136:152]
            batch = Batch(place, link, meter, connect)
            report["batch"] = batch
            report["worker"] = link.name
            report["job"] = len(job)
            try:
                batch.submit(job, min(args.memory or link.memory - OTHERS_MIB, link.memory))
            except Busy:
                break  # a batch whose client left still runs there
            batch.collect()
            link, said = batch.link, batch.text()
            declined = re.fullmatch(r"batch: (holds|another) toolchain (\w+) support (\w+) source (\w+) job (\w+)\n?", said)
            if batch.code != 2 or not declined or declined[5] != nonce.hex():
                break
            # No test of this job has started.
            batch.sent = False
            if declined[1] == "another":
                raise Incomplete(f"the worker has toolchain {declined[2][:12]} and this checkout {chain[:12]}. Nothing ran")
            if body == (body := (declined[3], declined[4])):
                raise Incomplete("the worker does not take the source")
            whole = declined[3] != hashlib.sha256(objects).hexdigest()
            if base and declined[4] != hashlib.sha256(base).hexdigest():
                base = None
        if batch.sent:
            if base is None and batch.code in (0, 1, 2):
                held.write(source)
            return batch, said, nonce
        batch.link.close()
        batch.link, last = None, batch.name
        if time.monotonic() > end:
            raise Incomplete(f"no worker was free within {args.queue} s")
        time.sleep(1)


def used():
    own, children = (resource.getrusage(who) for who in (resource.RUSAGE_SELF, resource.RUSAGE_CHILDREN))
    return own.ru_utime + own.ru_stime + children.ru_utime + children.ru_stime


def names(words):
    """Tests by their whole name, or as src/tests has them."""
    return [word if word.startswith("tests.") or word.endswith(".main") else f"tests.{word}.main" for word in words]


def run(args, connect=Link):
    began, cpu = time.monotonic(), used()
    # With the tests of this checkout, lang reads its source once for both.
    own = args.tree.resolve() == ROOT / "src"
    chain = None if own else toolchain()
    roots = names(args.test)
    meter = dict.fromkeys(("sent", "received", "round trips", "connections", "queued"), 0)
    report = {"host": args.host, "tests": [], "excluded": {}, "lost": None, "said": "", "link": meter, "batch": None}
    with tempfile.TemporaryDirectory(prefix="test-batch-") as tmp:
        tree = snapshot(args.tree.resolve(), Path(tmp) / "source")
        if args.all:
            roots = candidates(tree)
        if not roots or len(set(roots)) < len(roots):
            raise Incomplete("name each test once, or give --all")
        if own:
            add_worker(tree)
        said = check(tree, Path(tmp), [*roots, *WORKER_ROOTS] if own else roots)
        if own:
            deps = said[len(roots):]
            chain = toolchain() if None in deps else toolchain(tree, deps)
            for name in ("batch.g", "test_batch.g", "toolchain.g"):
                (tree / name).unlink()
        place, report["toolchain"] = (args.host, chain), chain
        rows = list(zip(roots, said))
        report["excluded"] = excluded(tree, rows)
        for root, deps in rows:
            if not deps and not named(tree, root):
                raise Incomplete(f"there is no test {root}")
        for root, why in report["excluded"].items():
            if not args.all:
                raise Incomplete(f"{root} needs another environment: {why}")
        wanted = [(root, bytes.fromhex("".join(deps.split()[:2])) if deps else bytes(64)) for root, deps in rows if root not in report["excluded"]]
        source = b"src/" + native.frames(tree)
        # What Bedrock says of a cell is not among what the cell printed.
        apart = {root: n for root, _ in wanted if (n := len(re.findall("^-- run: bedrock: ", text_of(tree, root), re.M)))}
    if len(wanted) > TESTS_MAX or len(source) > TREE_MAX:
        raise Incomplete(f"a batch has at most {TESTS_MAX} tests and {TREE_MAX} bytes of source, not {len(wanted)} and {len(source)}")
    report["tests"] = [{"root": root, "state": "not run", "apart": apart.get(root, 0)} for root, _ in wanted]
    prepared = time.monotonic()
    status, found = 2, None
    args.began = True
    try:
        batch, said, nonce = submit(args, place, source, wanted, report, connect)
        want = tuple(digest.hex() if isinstance(digest, bytes) else digest for digest in
                     (hashlib.sha256(source).digest(), hashlib.sha256(support()).digest(), chain))
        found = outcome(said, batch.code, len(wanted), want, nonce)
        report["said"] = said
        if found:
            status = batch.code
            for test, row in zip(report["tests"], found[0]):
                test.update(row)
            report["guest us"], report["compiler"] = found[1:]
        else:
            report["lost"] = "the supervisor ended without a result: " + {-1: "stopped", -2: "faulted"}.get(batch.code, f"exit {batch.code}")
    except Incomplete as error:
        report["lost"] = str(error)
    except KeyboardInterrupt:
        stopped = report["batch"] and report["batch"].sent and report["batch"].stop()
        report["lost"] = "interrupted, and " + ("the batch was stopped" if stopped else "the batch may still run" if report["batch"] and report["batch"].sent else "nothing ran")
    batch = report.pop("batch")
    if batch:
        if batch.link:
            batch.link.close()
        report["target"] = batch.target and "%d:%d" % struct.unpack("<IxxxxQ", batch.target)
        if not found and batch.sent:
            for test in report["tests"]:
                test["state"] = "unknown"
    ended = time.monotonic()
    report |= {"status": status, "source": hashlib.sha256(source).hexdigest(), "seconds": round(ended - began, 3),
               "prepare seconds": round(prepared - began, 3), "client cpu seconds": round(used() - cpu, 3)}
    return report


def show(report):
    for root, why in report["excluded"].items():
        print(f"excluded {root}: {why}")
    for test in report["tests"]:
        others, apart = test.get("others"), test["apart"]
        print(f"{test['state']:8} {test['root']}" + (f", judged by its own cell alone. It started about {others} more" if others else "")
              + (", without what Bedrock should say of it" if apart else ""))
    if report["status"] and report["said"]:
        print("\n".join("  | " + line for line in report["said"].split("batch: source ")[0].splitlines()))
    counts, link = {}, report["link"]
    for test in report["tests"]:
        counts[test["state"]] = counts.get(test["state"], 0) + 1
    compiled = report.get("guest us", {}).get("compiled")
    print(f"{'INCOMPLETE' if report['status'] == 2 else 'complete'} on {report['host']}, {report.get('worker', 'no worker')}: "
          + ", ".join(f"{n} {s}" for s, n in counts.items())
          + (f", {compiled} compiled" if compiled is not None else "")
          + f". {report['seconds']:.1f} s, {link['queued']:.1f} s of it waiting for a worker, {report['client cpu seconds']:.1f} s of CPU here, "
          + f"{link['sent']} B sent, {link['received']} B received"
          + (f". {report['lost']}" if report["lost"] else ""))


# ---- Setting workers up ----

def image(out, tree, chain):
    """The boot archive of a worker. Its programs are compiled as any other."""
    with tempfile.TemporaryDirectory(prefix="test-batch-") as tmp:
        tmp = Path(tmp)
        (tree / "toolchain.g").write_text(NAMED.format(chain))
        status = native.main(["--tree", str(tree), "--inputs", str(ROOT / "_build/native"), "--out", str(tmp / "bin"), "--jobs", "2",
                              *WORKER_ROOTS])
        if status:
            raise SystemExit(status)
        listing = tmp / "list"
        listing.write_text("dir /dev 0755 0 0\nnod /dev/console 0600 0 0 c 5 1\ndir /proc 0755 0 0\n"
                           f"file /cell {ROOT}/_build/cell-launcher 0755 0 0\nfile /init {ROOT}/_build/bedrock 0755 0 0\n"
                           f"file /supervise {tmp}/bin/test_batch.supervise.bin 0644 0 0\nfile /root {tmp}/bin/test_batch.root.bin 0644 0 0\n")
        out.write_bytes(subprocess.run([ROOT / "_build/linux/gen_init_cpio", "-t", "0", listing], capture_output=True, check=True).stdout)


WORKER = """#!/bin/sh
# {what} of tools/test-batch.py
cd "$(dirname "$0")" || exit 2
export GARDEN_INSTANCES="$PWD/i" GARDEN_RUN="{run}"
case $1 in lease) shift; exec python3 lease.py "$@";; esac
exec python3 garden host "$@"
"""


def up(args):
    if not KERNEL.exists() or KERNEL.stat().st_mtime < max(p.stat().st_mtime for p in kernel_inputs()):
        raise Incomplete("no kernel of what linux/ has: run gmake firecracker")
    system = shell(args.host, "uname -s", stdout=subprocess.PIPE, text=True).stdout.strip()
    if system not in ("Darwin", "Linux"):
        raise Incomplete(f"{args.host} does not answer as a Mac or a Linux machine does")
    with tempfile.TemporaryDirectory(prefix="test-batch-") as tmp:
        tree, tmp = worker_source(Path(tmp) / "source"), Path(tmp) / "out"
        tmp.mkdir()
        chain = toolchain(tree)
        where = home(chain)
        shutil.copy(KERNEL, tmp)
        for name in ("run.py", "agentport.py", "boots.py", "garden", "lease.py"):
            shutil.copy(ROOT / "host/firecracker" / name, tmp)
        image(tmp / "tests.cpio", tree, chain)
        options = args.run
        if system == "Darwin":  # Virtualization in Firecracker's place
            sys.path.insert(0, str(ROOT / "tests/firecracker"))
            from test import build_standin
            shutil.copy(build_standin(), tmp / "standin")
            options = f"--firecracker $PWD/standin {options}".strip()
        (tmp / "worker").write_text(WORKER.format(what="Workers", run=options))
        for number in range(args.count):
            instance = tmp / f"i/w{number}"
            instance.mkdir(parents=True)
            (instance / "instance.json").write_text(json.dumps({"memory": args.memory, "cpus": args.cpus, "initramfs": "tests.cpio", "line": LINE}))
        for name in ("worker", "garden"):
            (tmp / name).chmod(0o755)
        # Whole or not at all, and never over one that is there.
        pack = subprocess.Popen(["tar", "-C", tmp, "-czf", "-", "."], stdout=subprocess.PIPE, env=dict(os.environ, COPYFILE_DISABLE="1"))
        # The part is also the lock of an `up` that is at work.
        done = shell(args.host, f"set -e; umask 077; mkdir -p {PLACE}; mkdir {where}.part || exit 4; trap 'rm -rf {where}.part' EXIT; "
                     f"trap 'exit 1' HUP INT TERM; if [ -e {where} ]; then exit 3; fi; tar -C {where}.part -xzf -; "
                     f"for i in {where}.part/i/*; do dd if=/dev/null of=$i/store bs=1048576 seek=1024 2>/dev/null; done; mv {where}.part {where}",
                     stdin=pack.stdout)
        pack.stdout.close()
        pack.wait()
    if done.returncode:
        raise Incomplete({3: f"{args.host} has workers of this toolchain: `down` first",
                          4: f"another `up` of this toolchain is at work on {args.host}, or was cut off: `down` removes what it left"}
                         .get(done.returncode, "the workers could not be put there"))
    print(f"{args.count} workers of toolchain {chain[:12]} on {args.host}, each {args.cpus} vCPU and {args.memory} MiB. One boots when a batch needs it "
          "and ends after an hour without one.")


DOWN = """left() {{ rmdir {place} 2>/dev/null; echo 'nothing of this toolchain is left there'; exit 0; }}
# What an `up` that was cut off left.
if [ -e {where}.part ]; then rm -r {where}.part || exit 1; [ -e {where} ] || left; fi
if [ ! -e {where} ]; then
  others=$(ls {place} 2>/dev/null)
  [ "$others" ] || {{ echo 'no workers there'; exit 0; }}
  echo "no workers of toolchain {chain} there, which an edit of the source can change. --toolchain ends one of these:" $others >&2
  exit 1
fi
cd {where} || exit 1
runs() {{ ./worker instances | grep -q "^$1: running"; }}
halt() {{
  # A worker that ran a failing test ends with a complaint about it.
  if runs $1; then ./worker halt $1 >/dev/null 2>&1; fi
  if runs $1; then ./worker halt $1 cut=1; fi
}}
if [ -x worker ]; then
  touch closed || exit 1
  for i in i/*; do
    n=${{i#i/}}
    halt $n
    # A client may have been about to boot it. None can once this has the lease.
    tries=60
    until ./worker lease wait $n; do
      tries=$((tries - 1))
      if [ $tries = 0 ]; then echo "$n is still in use" >&2; exit 1; fi
      halt $n
    done
    halt $n
    if runs $n; then echo "$n does not end" >&2; exit 1; fi
  done
fi
cd
if ps -A -o command= | grep '[/]{where}/i/'; then echo 'something of it still runs' >&2; exit 1; fi
rm -r {where} || {{ echo 'not all of it could be deleted' >&2; exit 1; }}
left
"""


def down(args):
    chain = (args.toolchain or toolchain())[:12]
    if not re.fullmatch("[0-9a-f]{12}", chain):
        raise Incomplete("a toolchain is at least 12 digits")
    done = shell(args.host, DOWN.format(where=home(chain), chain=chain, place=PLACE))
    for path in STATE.glob(f"*.{chain}.*"):
        if done.returncode == 0 and path.name.startswith(re.sub(r"[^\w.-]", "-", args.host) + "."):
            path.unlink()
    return done.returncode


def listed(args):
    with tempfile.TemporaryDirectory(prefix="test-batch-") as tmp:
        tree = snapshot(args.tree.resolve(), Path(tmp) / "source")
        roots = candidates(tree)
        rows = list(zip(roots, check(tree, Path(tmp), roots)))
        why = excluded(tree, rows)
    rows = [(root, why.get(root) if deps else "lang refuses it") for root, deps in rows]
    for root, why in rows:
        print(f"{root}: {why}" if why else root)
    print(f"{sum(not why for _, why in rows)} of {len(rows)} can run on a plain worker. Files whose main takes an argument, "
          "which another program gives it, are not among them", file=sys.stderr)


def options(words):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    verbs = parser.add_subparsers(dest="verb", required=True)
    batch, which, start, end = (verbs.add_parser(name) for name in ("run", "list", "up", "down"))
    for verb in (batch, start, end):
        verb.add_argument("-n", "--host", required=True, help="an ssh destination, or `local`")
    for verb in (batch, which):
        verb.add_argument("--tree", type=Path, default=ROOT / "src", help="the source, in a git checkout")
    batch.add_argument("--all", action="store_true")
    batch.add_argument("--queue", type=int, default=600, help="seconds to wait for a free worker")
    batch.add_argument("--wait", type=float, default=60, help="seconds one test may take")
    batch.add_argument("--compile-seconds", type=int, default=120, help="seconds one compiler may take")
    batch.add_argument("--memory", type=int, help="MiB the supervisor and its compilers may use")
    batch.add_argument("--test-memory", type=int, default=256, help="MiB one test may use")
    batch.add_argument("--report", type=Path, help="write the result here as JSON")
    batch.add_argument("--state", type=Path, default=STATE, help=argparse.SUPPRESS)
    batch.add_argument("test", nargs="*")
    start.add_argument("--count", type=int, default=1, help="workers, so batches at once")
    start.add_argument("--cpus", type=int, default=1)
    start.add_argument("--memory", type=int, default=1024, help="MiB of each")
    start.add_argument("--run", default="", help="more words for host/firecracker/run.py, such as --kvm")
    end.add_argument("--toolchain", help="of an older checkout, as `up` named it")
    return parser.parse_args(words)


def main(words=None):
    args = options(words)
    try:
        if args.verb != "run":
            return {"up": up, "down": down, "list": listed}[args.verb](args) or 0
        # Once. The stop of the batch that it leads to is not cut short.
        def interrupted(*_):
            for number in (signal.SIGINT, signal.SIGTERM):
                signal.signal(number, signal.SIG_IGN)
            raise KeyboardInterrupt
        for number in (signal.SIGINT, signal.SIGTERM):
            signal.signal(number, interrupted)
        args.began = False
        report = run(args)
        show(report)
        if args.report:
            args.report.write_text(json.dumps(report, indent=1) + "\n")
        sys.stdout.flush()
        return report["status"]
    except KeyboardInterrupt:
        print("test-batch: interrupted. " + ("The batch may have run" if args.began else "Nothing ran"), file=sys.stderr)
        return 2
    except Exception as error:  # 1 is for a test that failed
        if not isinstance(error, (Incomplete, programs.Failure)):
            traceback.print_exc()
            print("test-batch: an error of its own. What it had sent may have run", file=sys.stderr)
            return 2
        print(f"test-batch: nothing ran: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
