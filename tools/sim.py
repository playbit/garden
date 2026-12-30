#!/usr/bin/env python3
"""Run a simulated scenario, stop anywhere in it, and replay it exactly.

    tools/sim.py run <scenario> [--seed N] [--repeat N] [--stop event:N|time:T [--then "step; state"]]
    tools/sim.py replay <trace> [--stop ...]

From the repository root after gmake full. docs/sim.md has the scenario and trace
formats, the order of events at one time and what is not deterministic. A
scenario passes with status 0, fails with 1 and cannot run with 2. A replay
returns 0 when every event and observation is the recorded one and 3 at the
first that differs, which it prints. Quitting at a stop is 0.
"""
import argparse
import hashlib
import operator
import os
import re
import select
import shlex
import signal
import socket
import subprocess
import sys
import time
from fractions import Fraction
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
OUT = BUILD / "sim"
FOREVER = 2**64 - 1
LAST = 12  # events shown with a failure
SCENARIO_VERSION = "garden-sim 1"
TRACE_VERSION = "garden-sim-trace 1"
OPS = {"==": operator.eq, "!=": operator.ne, "<": operator.lt, "<=": operator.le, ">": operator.gt, ">=": operator.ge}
UNITS = {"ns": 1, "us": 1000, "ms": 1000000, "s": 1000000000}


class Failed(Exception):
    """The scenario ran and what it expects is not so."""


class Ended(Failed):
    """The world's process is gone, or answers no more."""


class Broken(Exception):
    """The scenario cannot run: the file, the build or the host."""


class Diverged(Exception):
    """A replay's first record that is not the recorded one."""


class Quit(Exception):
    """The person at the prompt is done."""


def digest(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while part := f.read(1 << 20):
            h.update(part)
    return h.hexdigest()


def duration(text):
    m = re.fullmatch(r"(\d+)(ns|us|ms|s)", text)
    if not m:
        raise Broken(f"{text}: a duration is a whole number and ns, us, ms or s")
    return int(m[1]) * UNITS[m[2]]


def whole(text, most=2**64 - 1):
    if not re.fullmatch(r"[0-9]+", text) or int(text) > most:
        raise Broken(f"{text}: a whole number, 0 to {most}")
    return int(text)


def named(name):
    """A file of a look, which stays in _build/sim."""
    if not re.fullmatch(r"[A-Za-z0-9_-]+", name):
        raise Broken(f"{name}: a name is letters, digits, - and _")
    return OUT / name


def tool(*command):
    p = subprocess.run(command, cwd=ROOT, capture_output=True, text=True)
    if p.returncode:
        raise Broken(f"{command[0]}: {p.stderr.strip()}")
    return p.stdout.strip()


def git(*args):
    return subprocess.run(["git", *args], cwd=ROOT, capture_output=True, text=True).stdout.strip()


# ---- Worlds ---------------------------------------------------------------


class World:
    """One simulated machine, and the line protocol every world answers.

    A line to it is `run <until ns> <events>`, `pass <ns>`, `do <order>`,
    `state` or `halt`. It answers a run with an `event <n> <ns> <text>` a
    line and `stop <n> <ns> <why>`. A run that finds nothing to happen stops
    as `idle` and leaves the clock, which `pass` then moves. The rest get
    `ok`, `state <key>=<value>...` or `error <why>`."""

    patience = 60  # seconds without a byte before the world counts as stalled
    fixtures = ()
    display = scene = False  # whether it has pixels and a scene tree

    def __init__(self):
        self.pending = b""
        self.heard = None  # who takes the events, in answer to whatever line

    def ended(self):
        """What it said last has the host's times in it, so no result does."""
        print(self.last_words(), file=sys.stderr)
        raise Ended("the simulated machine ended")

    def line(self):
        while b"\n" not in self.pending:
            if not select.select([self.source], [], [], self.patience)[0]:
                raise Ended(f"stalled: no answer for {self.patience} s of the host's time")
            part = self.receive()
            if not part:
                self.ended()
            self.pending += part
        line, self.pending = self.pending.split(b"\n", 1)
        return line.decode("utf-8", "replace").rstrip("\r")

    def ask(self, command):
        self.send(command.encode() + b"\n")
        return self.answer(command)

    def answer(self, command):
        """What a line got, or the first stop, which no line asked for."""
        while True:
            line = self.line()
            kind, _, rest = line.partition(" ")
            if kind == "event":
                self.heard(rest)
            elif kind == "error":
                raise Broken(f"{command}: {rest}")
            elif kind in ("stop", "ok", "state"):
                return rest
            else:
                raise Broken(f"{command}: the world answered {line!r}")

    def state(self):
        return dict(part.split("=", 1) for part in self.ask("state").split())


class Storage(World):
    """The object store over a simulated drive, in a process of its own
    (tests/sim/storage.c)."""

    fixtures = ("_build/simstore",)

    def __init__(self, scenario, seed):
        super().__init__()
        program = ROOT / self.fixtures[0]
        self.process = subprocess.Popen([program, str(seed)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.PIPE, bufsize=0)
        self.source = self.process.stdout

    def receive(self):
        return self.source.read(65536)

    def send(self, data):
        try:
            self.process.stdin.write(data)
        except BrokenPipeError:
            pass  # the answer has what it said last, and its end

    def last_words(self):
        said = self.process.stderr.read().decode("utf-8", "replace").strip()
        return f"status {self.process.wait()}{': ' if said else ''}{said[-2000:]}"

    def close(self):
        self.process.kill()
        self.process.wait()


# Words of a boot that name a cell of the line: init wires them (run.sh).
ROLES = ("home=", "gateway=", "source=", "gpu=", "clipboard=", "fs=", "compositor=", "llm=")


class Garden(World):
    """The whole of Garden in a VM, Bedrock on virtual time (bedrock/sim.c).
    No window, no network device, and a blank store of the run's own. The
    orders go over the console port another Garden's bytes would come on."""

    display = True

    def __init__(self, scenario, seed):
        super().__init__()
        self.name = f"sim{os.getpid()}"
        self.sockets = BUILD / f"{self.name}.peer.sock", BUILD / f"{self.name}.sock"
        self.store = BUILD / f"{self.name}.store.img"
        self.console = OUT / f"{Path(scenario.name).stem}-{seed}.console"
        self.pid = BUILD / f"{self.name}.pid"
        machine = ["_build/vzrun", "_build/linux/Image", "_build/initramfs.cpio"]
        words = [w for w in scenario.boot if "=" in w]
        cells = [w for w in scenario.boot if "=" not in w]
        for f in machine + cells:
            if not (ROOT / f).is_file():
                raise Broken(f"{f}: no such file (run gmake, or for a test tools/build-app.sh)")
        self.scene = any(w.startswith("gateway=") for w in words)
        words, cells = self.boot_line(words, cells)
        line = " ".join(["console=hvc0 share=garden driver_async_probe=virtio-pci", f"sim={seed}",
                         *words, "--", *("/garden/" + c for c in cells)])
        self.fixtures = (*machine, *cells)
        OUT.mkdir(parents=True, exist_ok=True)
        with open(self.store, "wb") as f:
            f.truncate(1 << 40)  # sparse; the disk holds what is written
        self.process = subprocess.Popen(
            [*machine, line, "2048", "4", f"share={ROOT}", f"disk={self.store}", f"pid={self.pid}",
             f"peer={self.sockets[0]}", f"agent={self.sockets[1]}",
             *(["gpu=1"] if any(w.startswith("gpu=") for w in words) else [])],
            cwd=ROOT, env={**os.environ, "GARDEN_BUILD_PORT": "0"},  # no compiler, which runs on host time
            stdin=subprocess.DEVNULL, stdout=open(self.console, "wb"), stderr=subprocess.STDOUT)
        try:
            self.source = self.connect()
        except BaseException:
            self.close()
            raise

    def boot_line(self, words, cells):
        """The words and binaries of the line, with what run.sh adds."""
        roles = any(w.startswith(ROLES) for w in words)
        if not roles:
            for i, cell in enumerate(cells):
                deps = Path(cell.removesuffix(".bin") + ".deps")
                if (ROOT / deps).is_file() and re.search(r"^(prog|binary) ", (ROOT / deps).read_text(), re.M):
                    words = words + [tool("python3", "tools/selection.py", str(i), cell)]
            roles = any(tool("_build/garden", "--binary-needs-resources", c) == "1" for c in cells)
        if roles:
            words = words + [f"first={len(cells)}"]
            cells = cells + ["_build/apps/init.bin"]
        elif not any(w.startswith(("cellshare=", "first=")) for w in words):
            words = words + ["cellshare=2"]
        return words, cells

    def connect(self):
        deadline = time.monotonic() + 20
        while True:
            s = socket.socket(socket.AF_UNIX)
            try:
                s.connect(os.path.relpath(self.sockets[0]))  # a socket's path is 103 bytes at most
                return s
            except OSError:
                s.close()
                if self.process.poll() is not None or time.monotonic() > deadline:
                    raise Broken("the VM did not start:\n" + self.last_words()) from None
                time.sleep(0.02)

    def receive(self):
        try:
            return self.source.recv(65536)
        except OSError:
            return b""

    def send(self, data):
        try:
            self.source.sendall(data)
        except OSError:
            pass  # as Storage's

    def last_words(self):
        return "\n".join(self.console.read_text(errors="replace").splitlines()[-15:])

    def tree(self):
        """The scene, asked of the gateway as a person does, on a clock that stands."""
        lines = tool("_build/garden", "tree", "-n", self.name).splitlines(keepends=True)
        return "".join(l for l in lines if not l.startswith("garden: "))  # how long it took

    def close(self):
        self.process.kill()
        self.process.wait()
        for f in (*self.sockets, self.store, self.pid):
            f.unlink(missing_ok=True)


WORLDS = {"storage": Storage, "garden": Garden}


# ---- Scenarios ------------------------------------------------------------


class Scenario:
    """The text of a scenario: its settings, then its steps in order."""

    def __init__(self, text, name):
        self.text, self.name = text, name
        self.world, self.seed, self.limit, self.steps = None, None, 10000, []
        self.boot = []  # the garden world's words and cells
        self.unrecorded = []  # texts of lines that say how long the host took
        self.finds = {}  # names of values in the scene tree, each a pattern
        lines = text.splitlines()
        if not lines or lines[0].strip() != SCENARIO_VERSION:
            raise Broken(f"{name}: the first line is not '{SCENARIO_VERSION}'")
        for number, line in enumerate(lines[1:], 2):
            try:
                words = shlex.split(line, comments=True)
            except ValueError as e:
                raise Broken(f"{name}:{number}: {e}") from None
            if not words:
                continue
            verb, args = words[0], words[1:]
            if verb in ("world", "seed", "limit"):
                if self.steps or len(args) != 1:
                    raise Broken(f"{name}:{number}: {verb} takes one value, before the first step")
                setattr(self, verb, args[0] if verb == "world" else whole(args[0]))
            elif verb == "boot":
                self.boot += args
            elif verb == "unrecorded":
                self.unrecorded += args
            elif verb == "find":
                try:
                    self.finds[args[0]] = re.compile(args[1], re.M)
                except (IndexError, re.error) as e:
                    raise Broken(f"{name}:{number}: find takes a name and a regular expression: {e}") from None
            elif hasattr(Run, "do_" + verb.replace("-", "_")):
                self.steps.append((number, verb, args))
            else:
                raise Broken(f"{name}:{number}: no step is called {verb}")
        if self.world not in WORLDS:
            raise Broken(f"{name}: world is one of {', '.join(WORLDS)}")
        if self.seed is None:
            raise Broken(f"{name}: no seed")


class Run:
    """One run of a scenario in a fresh world. Its records, events and
    observations in order, are what a trace saves and a replay compares."""

    def __init__(self, scenario, seed, recorded=None, stop=None, then=None):
        self.scenario, self.seed = scenario, seed
        self.recorded, self.stop, self.then = recorded, stop, then
        self.records, self.events, self.marks = [], [], {}
        self.since = 0  # events before the last mark
        self.now = self.count = 0
        self.at = 0  # the scenario's line
        self.result = None

    # -- records

    def record(self, kind, text):
        entry = f"{kind} {text}"
        if self.recorded is not None:
            n = len(self.records)
            expected = self.recorded[n] if n < len(self.recorded) else "nothing: the recording ends here"
            if entry != expected:
                before = "".join(f"      {r}\n" for r in self.records[-LAST:])
                raise Diverged(f"record {n + 1} differs, at line {self.at} of {self.scenario.name}\n{before}"
                               f"  expected {expected}\n  actual   {entry}")
        self.records.append(entry)

    def heard(self, rest):
        number, at, text = rest.split(" ", 2)
        self.count, self.now = int(number), int(at)
        if text.startswith("say ") and any(u in text for u in self.scenario.unrecorded):
            return
        self.record("event", rest)
        self.events.append(rest)
        if text.startswith("FAIL "):
            self.broken = self.broken or text[5:]

    def stopped(self, rest):
        count, at, why = rest.split()
        self.count, self.now = int(count), int(at)
        if self.broken:
            raise Failed(self.broken)
        return why

    # -- time

    def advance(self, until, events):
        """Let the world run to a time or for a count of events, whichever is
        first, and past the stop asked for on the command line."""
        last = self.count + events
        while True:
            limit, to = last - self.count, until
            if self.stop:
                limit = min(limit, self.stop[1] - self.count) if self.stop[0] == "event" else limit
                to = min(to, self.stop[1]) if self.stop[0] == "time" else to
            why = self.go_on(to, max(limit, 0), until != FOREVER)
            if self.reached():
                self.prompt()
            elif why == "events" and self.count < last:
                continue
            else:
                return why
            if self.count >= last or self.now >= until:
                return "events" if self.count >= last else "time"

    def reached(self):
        """Whether the stop is here, which it is once."""
        here = self.stop and (self.count if self.stop[0] == "event" else self.now) >= self.stop[1]
        self.stop = None if here else self.stop
        return here

    def go_on(self, to, events, passes):
        """The world runs to a time or a count of events. passes: the time
        passes also when nothing is left to happen in it."""
        why = self.stopped(self.world.ask(f"run {to} {events}"))
        return self.stopped(self.world.ask(f"pass {to}")) if why == "idle" and passes else why

    def moment(self, text):
        """<mark>, <mark>+<duration> or +<duration> from now, in nanoseconds."""
        name, plus, more = text.partition("+")
        if name and name not in self.marks:
            raise Broken(f"no mark is called {name}")
        return (self.marks[name] if name else self.now) + (duration(more) if plus else 0)

    # -- the steps a scenario is made of

    def do_do(self, *words):
        """The world counts time in nanoseconds: 20ms reaches it as 20000000."""
        words = [str(duration(w)) if re.fullmatch(r"\d+(ns|us|ms|s)", w) else w for w in words]
        self.world.ask("do " + " ".join(words))
        if self.broken:
            raise Failed(self.broken)

    def do_mark(self, name):
        self.marks[name] = self.now
        self.since = len(self.events)

    def do_run(self, to):
        until = FOREVER if to == "idle" else self.moment(to)
        if until < self.now:
            raise Broken(f"{to} is {self.now - until} ns ago")
        self.run_to(until)

    def run_to(self, until):
        if self.advance(until, self.scenario.limit) == "events":
            raise Failed(f"runaway: {self.scenario.limit} events before {until} ns")

    def do_aim(self, ahead):
        """To the next moment from which a vblank is exactly that far ahead:
        a frame is then drawn that long after what is done now."""
        if not self.world.display:
            raise Broken("this world has no display")
        state = self.world.state()
        period, ahead = int(state["period"]), duration(ahead)
        first = self.marks["start"]  # the vblanks' grid begins there
        self.run_to(self.now + (first - self.now - ahead) % period)

    def do_freeze(self, wait):
        """The host's time goes on and the run's stands: nothing may change."""
        def seen():
            return self.world.state(), self.scene() if self.world.scene else ""
        before = seen()
        time.sleep(duration(wait) / UNITS["s"])
        if seen() != before:
            raise Failed(f"{wait} of the host's time changed a world whose clock stands")

    def do_step(self, count="1"):
        self.advance(FOREVER, whole(count))

    def do_until(self, text):
        for _ in range(self.scenario.limit):
            before = len(self.events)
            if self.advance(FOREVER, 1) == "idle":
                raise Failed(f"idle, and no event says {text!r}")
            if any(text in e for e in self.events[before:]):
                return
        raise Failed(f"runaway: {self.scenario.limit} events and none says {text!r}")

    def do_expect(self, *words):
        if words[0] in ("event", "no") and words[-2] == "event":
            found = [e for e in self.events[self.since:] if words[-1] in e]
            if bool(found) == (words[0] == "no"):
                raise Failed(f"since the last mark {'an' if found else 'no'} event says {words[-1]!r}"
                             + (f": {found[0]}" if found else ""))
            return
        if len(words) not in (3, 4):
            raise Broken("expect <key> <op> <value>, expect <key> ~ <value> <tolerance>, or expect [no] event <text>")
        key, op, value = words[:3]
        actual = self.look(key)
        self.record("see", f"{key} {actual}")
        if op == "~" and len(words) == 4:
            good = abs(Fraction(actual) - Fraction(value)) <= Fraction(words[3])
        elif op in OPS:
            wanted = self.look(value[1:]) if value.startswith("$") else value
            both = [actual, wanted]
            if all(re.fullmatch(r"-?\d+(\.\d+)?", v) for v in both):
                both = [Fraction(v) for v in both]  # exact: a time may be past 2^53
            good = OPS[op](*both)
        else:
            raise Broken(f"{op}: one of {' '.join(OPS)} or ~ with a tolerance")
        if not good:
            raise Failed(f"expected {' '.join(words)}: it is {actual}")

    def do_shot(self, name):
        """The shown frame's pixels, in _build/sim/<name>.png."""
        self.save_shot(name)
        self.record("see", f"shot {name} frame {self.look('shown')}")

    def do_tree(self, name):
        """The shown frame's scene, in _build/sim/<name>.tree."""
        path = self.save_tree(name)
        self.record("see", f"tree {name} frame {self.look('shown')} sha256 {digest(path)[:16]}")

    def save_shot(self, name):
        if not self.world.display:
            raise Broken("this world has no display")
        path = named(name).with_suffix(".png")
        self.world.ask(f"do shot {name}")
        return path

    def save_tree(self, name):
        path = named(name).with_suffix(".tree")
        path.write_text(self.tree())
        return path

    def tree(self):
        if not self.world.scene:
            raise Broken("this world has no scene: that takes a boot with gateway=")
        tree, shown = self.scene(), self.look("shown")
        if not tree.startswith(f"frame {shown}: "):
            raise Failed(f"frame {shown} is shown and the scene tree is of {tree[:20]!r}")
        return tree

    def scene(self):
        try:
            return self.world.tree()
        except Broken:
            self.world.state()  # the run may have ended or failed while it was answered
            if self.broken:
                raise Failed(self.broken) from None
            raise

    def look(self, key):
        """A value of the world's state, or what a find's pattern has in its
        first group, or matches, where it first matches the scene tree."""
        if key in self.scenario.finds:
            found = self.scenario.finds[key].search(self.tree())
            if not found:
                raise Failed(f"nothing in the scene tree matches {key}: {self.scenario.finds[key].pattern}")
            return found[1] if found.re.groups else found[0]
        seen = self.world.state()
        if key not in seen:
            raise Broken(f"no state is called {key}: {' '.join(seen)}")
        return seen[key]

    # -- the prompt

    def prompt(self):
        """Stopped between two events: look, step, go on."""
        script = [c.strip() for c in self.then.split(";")] if self.then is not None else None
        print(f"stopped after event {self.count} at {self.now} ns, line {self.at} of {self.scenario.name}")
        while True:
            if script is not None:
                if not script:
                    raise Quit
                line = script.pop(0)
                print(f"(sim) {line}")
            else:
                try:
                    line = input("(sim) ")
                except EOFError:
                    raise Quit from None
            words = line.split()
            verb, args = (words[0], words[1:]) if words else ("", [])
            if verb == "continue":
                return
            if verb == "quit":
                raise Quit
            try:
                self.command(verb, args)
            except Ended:
                raise
            except (Broken, Failed) as e:
                print(e)

    def command(self, verb, args):
        before = len(self.events)
        if verb == "step":
            self.look_at(FOREVER, whole(args[0]) if args else 1)
        elif verb == "run" and args:
            self.look_at(self.moment(args[0]), self.scenario.limit)
        elif verb == "events":
            before = max(0, before - (whole(args[0]) if args else LAST))
        elif verb == "state":
            print("\n".join(f"  {k} {v}" for k, v in self.world.state().items()))
        elif verb == "see" and args:
            print(f"  {args[0]} {self.look(args[0])}")
        elif verb == "tree" and args:
            print(f"  {shown(self.save_tree(args[0]))}")
        elif verb == "shot" and args:
            print(f"  {shown(self.save_shot(args[0]))}")
        elif verb:
            print("step [n], run <mark>+<duration> or +<duration>, events [n], state,\n"
                  "see <key>, tree <name>, shot <name>, continue, quit")
        for event in self.events[before:]:
            print(" ", event)

    def look_at(self, until, events):
        why = self.go_on(until, events, until != FOREVER)
        print(f"  event {self.count}, {self.now} ns, stopped by {why}")

    # -- the whole

    def after_step(self):
        """An order is an instant of its own and may have reached the stop, and
        a failure may have come while a look or the prompt was answered."""
        if not self.broken and self.reached():
            self.prompt()
        if self.broken:
            raise Failed(self.broken)

    def go(self):
        self.broken = None
        self.world = WORLDS[self.scenario.world](self.scenario, self.seed)
        self.world.heard = self.heard
        try:
            self.stopped(self.world.answer("the start"))
            self.do_mark("start")
            self.since = 0  # what ran before the clock's first step counts
            self.after_step()
            for self.at, verb, args in self.scenario.steps:
                try:
                    getattr(self, "do_" + verb.replace("-", "_"))(*args)
                except (Broken, TypeError, ValueError, IndexError, ZeroDivisionError) as e:
                    if not self.broken:
                        raise Broken(f"{self.scenario.name}:{self.at}: {verb}: {e}") from None
                self.after_step()
            self.result = "passed"
        except Ended as e:
            if not self.records:
                raise Broken(f"{e} before its first event") from None
            self.result = f"failed at line {self.at}: {self.broken or e}"
        except Failed as e:
            self.result = f"failed at line {self.at}: {self.broken or e}"
            if self.broken and self.reached():
                try:
                    self.prompt()
                except Ended:
                    pass  # the failure came first
        finally:
            self.world.close()
        if self.recorded is not None and len(self.records) < len(self.recorded):
            raise Diverged(f"the run ended after record {len(self.records)}\n"
                           f"  expected {self.recorded[len(self.records)]}\n  actual   nothing: {self.result}")
        if self.stop:
            print(f"the run never reached --stop {self.stop[0]}:{self.stop[1]}{'ns' if self.stop[0] == 'time' else ''}")
        return self.result


# ---- Traces ---------------------------------------------------------------


def shown(path):
    path = Path(path).resolve()
    return str(path.relative_to(ROOT)) if path.is_relative_to(ROOT) else str(path)


def save(run, path):
    path.parent.mkdir(parents=True, exist_ok=True)
    scenario = run.scenario
    head = [TRACE_VERSION, f"scenario {scenario.name} {hashlib.sha256(scenario.text.encode()).hexdigest()}",
            f"seed {run.seed}",
            f"build {git('rev-parse', 'HEAD')}{' with changes' if git('status', '--porcelain') else ''}"]
    head += [f"fixture {f} {digest(ROOT / f)}" for f in run.world.fixtures]
    head += [f"replay python3 tools/sim.py replay {shown(path)}", f"result {run.result}"]
    body = ["| " + line for line in scenario.text.splitlines()]
    path.write_text("\n".join(head + body + run.records) + "\n")


def load(path):
    lines = Path(path).read_text().splitlines()
    if not lines or lines[0] != TRACE_VERSION:
        raise Broken(f"{path}: the first line is not '{TRACE_VERSION}'")
    head = [l for l in lines[1:] if re.match(r"(scenario|seed|build|fixture|replay|result) ", l)]
    text = "\n".join(l[2:] for l in lines if l.startswith("| ")) + "\n"
    records = [l for l in lines if re.match(r"(event|see) ", l)]
    first = {l.split(" ", 1)[0]: l.split(" ", 1)[1] for l in head}
    if missing := {"scenario", "seed", "result"} - first.keys():
        raise Broken(f"{path}: no {' or '.join(sorted(missing))} line")
    name, identity = first["scenario"].rsplit(" ", 1)
    if hashlib.sha256(text.encode()).hexdigest() != identity:
        raise Broken(f"{path}: the scenario in it is not the one its header names")
    fixtures = [l.split(" ")[1:] for l in head if l.startswith("fixture ")]
    return Scenario(text, name), whole(first["seed"]), fixtures, first["result"], records


def report(run):
    print(f"sim: {run.scenario.name}, seed {run.seed}: {run.result}")
    if run.result != "passed":
        print(f"last events of {run.count}, at {run.now} ns:")
        for event in run.events[-LAST:]:
            print(" ", event)


def stop_at(text):
    kind, _, value = text.partition(":")
    if kind == "event" and value.isdigit():
        return kind, int(value)
    if kind == "time":
        return kind, duration(value)
    raise argparse.ArgumentTypeError("event:<number> or time:<duration>, as time:1090ms")


def run_command(args):
    text = Path(args.file).read_text()
    text = text if text.endswith("\n") else text + "\n"
    scenario = Scenario(text, shown(args.file))
    seed = scenario.seed if args.seed is None else args.seed
    first = None
    for _ in range(args.repeat):
        run = Run(scenario, seed, first and first.records, args.stop, args.then)
        try:
            run.go()
        except Diverged as e:
            print(f"sim: {scenario.name}, seed {seed}: not the same twice: {e}")
            return 3
        if first and run.result != first.result:
            print(f"sim: {scenario.name}, seed {seed}: not the same twice: {first.result}, then {run.result}")
            return 3
        first = first or run
    path = OUT / f"{Path(args.file).stem}-{seed}.trace"
    save(first, path)
    report(first)
    print(f"{len(first.records)} records{f', the same {args.repeat} times' if args.repeat > 1 else ''}. Replay them with")
    print(f"  python3 tools/sim.py replay {shown(path)}")
    return 0 if first.result == "passed" else 1


def replay_command(args):
    scenario, seed, fixtures, result, records = load(args.file)
    for path, identity in fixtures:
        if not (ROOT / path).exists() or digest(ROOT / path) != identity:
            print(f"sim: {path} is not the build that was recorded")
    run = Run(scenario, seed, records, args.stop, args.then)
    try:
        run.go()
    except Diverged as e:
        print(f"sim: {scenario.name}, seed {seed}: {e}")
        return 3
    report(run)
    if run.result != result:
        print(f"the recording {result}")
        return 3
    print(f"all {len(records)} records are the recorded ones")
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(required=True)
    one = commands.add_parser("run", help="run a scenario and save its trace")
    one.add_argument("file", metavar="scenario")
    one.add_argument("--seed", type=int)
    one.add_argument("--repeat", type=int, default=1, help="run it so many times, each in a fresh world, and compare")
    one.set_defaults(go=run_command)
    again = commands.add_parser("replay", help="run a trace's scenario again and compare every record")
    again.add_argument("file", metavar="trace")
    again.set_defaults(go=replay_command)
    for p in (one, again):
        p.add_argument("--stop", type=stop_at, metavar="event:N|time:T", help="stop there and take commands")
        p.add_argument("--then", metavar="COMMANDS", help="the commands, separated by ;, in place of a terminal's")
    args = parser.parse_args()
    if args.then is not None and not args.stop:
        parser.error("--then goes with --stop")
    if getattr(args, "repeat", 1) < 1:
        parser.error("--repeat is 1 or more")
    for s in (signal.SIGTERM, signal.SIGHUP):
        if signal.getsignal(s) != signal.SIG_IGN:  # as nohup leaves it
            signal.signal(s, lambda number, _: sys.exit(128 + number))  # closes the world on the way out
    args.file = Path(args.file).resolve()
    os.chdir(ROOT)
    if args.seed is not None and not 0 <= args.seed < 2**64 if hasattr(args, "seed") else False:
        parser.error("a seed is 0 to 2^64 - 1")
    try:
        return args.go(args)
    except Quit:
        return 0
    except (Broken, OSError, UnicodeDecodeError) as e:
        print(f"sim: {e}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
