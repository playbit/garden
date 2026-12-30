"""What does it cost to forget compiler results at a restart?

Run after gmake, from the root of a checkout with a short path:

    python3 -u tests/compiler/reuse.py [--rounds 5] [--out _build/reuse.jsonl]

One installed desktop is cloned for three policies that take turns: today's
persistent cache, results reused only within the boot that made them, and
the latter with selections kept by name. Each trial runs one edit trace over
three boots, keeps a discarded draft's program across a restart, boots twice
without a compiler and collects. A line of JSON a step goes to --out, and
--summary FILE prints the tables from it.

The policy is a test-only copy of init (tests/fixtures/build-reuse.h). It
turns a cache hit into a miss where a request can lead to a compiler job.
The key, the rows and every check of a service or a collection stay init's.
Bedrock is the one that reports each cell's peak memory (rss.c), and the
images are signed as source.py signs them.
"""
import argparse
import ctypes
from collections import defaultdict
import json
import os
from pathlib import Path
import re
import shutil
import socket
import statistics
import struct
import subprocess
import sys
import tempfile
import time

import source
from source import BUILD, MAC, ROOT, digest

sys.path.insert(0, str(ROOT / "tests"))
from desktop.recovery import cell_records, press, select_window, wait  # noqa: E402
from portbench import record, send  # noqa: E402

POLICIES = ("persistent", "boot", "kept")
OPTIONS = ("offscreen=1", "service=0", "network=0")
HASH = r"[a-f0-9]{64}"
BOX = r'visible ([\d.]+),([\d.]+) ([\d.]+)x([\d.]+) color \w+ '
# Each line of init that asks whether a program is built already, and what
# the study's copy asks instead. store_build's says what this boot made.
PATCHES = (
    ("static int64_t store_build(\n", "static void study_built(const uint8_t key[COMPILED_KEY]);\n\n"
     "static int64_t store_build(\n"),
    ("    held = asked;\n    garbage |= r >= 0;\n", "    held = asked;\n    garbage |= r >= 0;\n"
     "    if (r >= 0)\n        study_built(key);\n"),
    ("static int64_t resolve_code(\n", '#include "tests/fixtures/build-reuse.h"\n\nstatic int64_t resolve_code(\n'),
    ("    int64_t o = compiled_object(key, result);\n    if (o == INIT_E_NOBINARY) {\n        int64_t r = build",
     "    int64_t o = study_object(key, result);\n    if (o == INIT_E_NOBINARY) {\n        int64_t r = build"),
    ("        int64_t             r = compiled_row(key, &build);\n",
     "        int64_t             r = study_row(key, &build, source ? STUDY_REQUEST : STUDY_CHILD);\n"),
    ("    int64_t o = compiled_object(key, &built);\n", "    int64_t o = study_object(key, &built);\n"),
)
PROGRAMS = {
    "note.g": 'fn main = print "note 0\\n"\n',
    "diary.g": "fn pages -> int = 0\n",
    # A program with a child of its own, as Music Box has an encoder.
    "album.g": ('fn main = {\n  if let child = spawn prog encoder.main 20 then {\n    let n = try await child\n'
                '    print "album " n "\\n"\n  } else print "album without encoder\\n"\n}\n'),
    "encoder.g": "fn main n int = exit (2 * n)\n",
}


class Usage(ctypes.Structure):
    """rusage_info_v4 of <sys/resource.h>."""
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(name, ctypes.c_uint64) for name in (
        "user", "system", "idle_wakeups", "interrupt_wakeups", "pageins", "wired", "resident", "footprint",
        "start", "exit", "child_user", "child_system", "child_idle", "child_interrupt", "child_pageins",
        "child_elapsed", "read", "written", "qos0", "qos1", "qos2", "qos3", "qos4", "qos5", "qos6",
        "billed", "serviced", "logical_writes", "max_footprint", "instructions", "cycles", "billed_energy",
        "serviced_energy", "interval_footprint", "runnable")]


class Timebase(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]


LIBC = ctypes.CDLL(None, use_errno=True)
TICK = Timebase()
LIBC.mach_timebase_info(ctypes.byref(TICK))


def usage(pids):
    """CPU milliseconds of the runner and its VM so far, and the VM's peak footprint in MiB."""
    ticks = peak = 0
    for pid in pids:
        u = Usage()
        assert LIBC.proc_pid_rusage(pid, 4, ctypes.byref(u)) == 0, pid
        ticks += u.user + u.system
        peak = max(peak, u.max_footprint)
    return ticks * TICK.numer / TICK.denom / 1e6, peak / (1 << 20)


def until(probe, what, seconds=60):
    """desktop.recovery.wait, looking often enough to time what it waits for."""
    end = time.monotonic() + seconds
    while not (value := probe()):
        if time.monotonic() > end:
            raise RuntimeError("timed out waiting for " + what)
        time.sleep(.005)
    return value


def study_init(work):
    """init with the study's lookups, built as gmake builds init."""
    text = (ROOT / "apps/init.c").read_text()
    for name in ("stock", "study"):
        out = work / name
        out.mkdir()
        if name == "study":
            for old, new in PATCHES:
                assert text.count(old) == 1, old
                text = text.replace(old, new)
        (out / "init.c").write_text(text)
        subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env", out / "init.c", out], cwd=ROOT, check=True)
    assert (work / "stock/app.bin").read_bytes() == (BUILD / "apps/init.bin").read_bytes(), "init's recipe changed"
    return (work / "study/app.bin").read_bytes()


def image(build, init):
    """The installed Source and compiler with another init, signed like source.py's images."""
    MAC.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(BUILD / "apps/source.bin", MAC / "frozen.bin")
    source.image(build, MAC, "frozen", measured=True)
    if init:
        (build / "apps/init.bin").write_bytes(init)
        grants = (build / "grants").read_bytes()
        (build / "grants").write_bytes(grants[:32] + digest(init) + grants[64:])
        with (build / "initramfs.cpio").open("wb") as out:
            subprocess.run([BUILD / "linux/gen_init_cpio", build / "image.list"], check=True, stdout=out)
        source.sign(build)
    shutil.copyfile(BUILD / "native/measure-bedrock", build / "bedrock")
    for name in ("fs.g.bin", "bootstrap.g.bin", "home.g.bin", "gpu.g.bin", "clipboard.g.bin"):
        shutil.copyfile(BUILD / "apps" / name, build / "apps" / name)


class Study:
    def __init__(self, profile, build, name, console, garden, out):
        self.profile, self.build, self.name = profile, build, name
        self.console, self.garden, self.out = console, garden, out
        self.disk = profile / "disk.img"
        self.row = {}

    # Disks

    def clone(self, old, new):
        fresh = self.profile / "fresh.img"
        subprocess.run(["cp", "-c", old, fresh], check=True)
        fresh.replace(new)

    def manage(self):
        """The services alone, to reach the store without a desktop."""
        self.garden("boot", *OPTIONS, "gateway=0", "source=1", "_build/apps/gateway.g.bin", "_build/apps/source.bin")

    def install(self):
        """A desktop from source, confirmed and shut down, for every policy to start from."""
        tree = self.profile / "src"
        shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
        for name, text in PROGRAMS.items():
            (tree / name).write_text(text)
        platform = tree / "sys/platform.g"
        text = platform.read_text()
        assert digest((BUILD / "apps/source.bin").read_bytes()).hex() in text
        plain, measured = (digest(p.read_bytes()).hex() for p in (BUILD / "bedrock", self.build / "bedrock"))
        assert text.count(plain) == 1
        platform.write_text(text.replace(plain, measured))
        self.garden("boot", *OPTIONS, "gateway=0", "source=1", "fs=2", "_build/apps/gateway.g.bin",
                    "_build/apps/source.bin", "_build/apps/fs.g.bin")
        self.garden("src", "import", tree)
        root = self.garden("src", "hash", "main", "sys.garden.main").split()[0]
        self.attach()
        self.step("stage", lambda: self.garden("stage", root) and None)
        self.garden("activate", root)
        wait(lambda: b"current copied to good" in self.console.read_bytes(), "the installed desktop", 120)
        self.garden("halt")
        self.disk.rename(self.profile / "base.img")
        for policy in POLICIES:
            self.clone(self.profile / "base.img", self.disk)
            self.manage()
            self.garden("pin", "study/" + policy, digest(b"").hex())
            base = self.sizes()
            self.garden("halt")
            self.disk.rename(self.profile / (policy + ".img"))
        self.write(dict(step="base", sizes=base))

    # Observation

    @staticmethod
    def jobs(log):
        return re.findall(rb"native: build (\w+) \w+", log)

    def step(self, name, act):
        """Run act, which returns once its output shows, and write down what it took."""
        at = self.console.stat().st_size if self.console.exists() else 0
        if name == "boot":
            at, cpu = 0, 0
        else:
            cpu, _ = usage(self.pids)
        begin = time.perf_counter()
        extra = act() or {}
        ms = (time.perf_counter() - begin) * 1e3
        if name == "boot":
            self.attach()
        after, peak = usage(self.pids)
        time.sleep(.2)  # The last lines of the console can come after the answer.
        log = self.console.read_bytes()[at:]
        lookups = re.findall(rb"study: (request|child  ) (\w+) row (\d) made (\d) kept (\d) use (\d)", log)
        row = dict(self.row, step=name, ms=round(ms, 1), cpu_ms=round(after - cpu, 1), vm_peak_mib=round(peak, 1),
                   jobs=[j.decode()[:12] for j in self.jobs(log)],
                   cell_peak_mib=round(max(map(int, re.findall(rb"reaped KiB (\d+)", log)), default=0) / 1024, 1),
                   lookups=[(a.strip().decode(), p.decode()[:12], *map(int, flags)) for a, p, *flags in lookups],
                   load=round(os.getloadavg()[0], 1), **extra)
        self.write(row)
        return extra

    def attach(self):
        self.pids = [int(p) for p in subprocess.check_output(["lsof", "-t", self.disk], text=True).split()]
        assert self.pids

    def write(self, row):
        self.out.write(json.dumps(row) + "\n")
        self.out.flush()

    def said(self, text, act):
        at = self.console.stat().st_size
        answer = act()
        until(lambda: text.encode() in self.console.read_bytes()[at:], text)
        return answer

    def drawn(self, label, act):
        """act starts label. Wait for the first glyphs of that very cell on the display."""
        answer = act()
        slot, _ = cell_records(self.name, self.build)[label]
        with socket.socket(socket.AF_UNIX) as sock:
            sock.settimeout(30)
            sock.connect(str(self.build / (self.name + ".sock")))
            end = time.monotonic() + 30
            while time.monotonic() < end:
                send(sock, 7)  # AGENT_TREE
                shown = False
                while True:
                    kind, data = record(sock)
                    if kind == 105:  # NODE: cell, visible w and h, node.kind (std.scene.store.TreeNode)
                        cell, = struct.unpack_from("<I", data)
                        w, h = struct.unpack_from("<ff", data, 24)
                        what, = struct.unpack_from("<I", data, 56)
                        shown |= cell == slot and what == 6 and w * h > 0
                    if kind in (107, 108):
                        break
                if shown:
                    return answer
                time.sleep(.01)
        raise RuntimeError(label + " drew nothing")

    # The trace

    def boot(self, *options, shows="cove|Your first drawing"):
        """Boot until Home shows the files, or its first window on a packaged line."""
        def act():
            self.garden("boot", *OPTIONS, *options)
            until(lambda: re.search('"(' + shows + ')"', self.garden("tree")), "Home", 120)
        self.step("boot", act)

    def linked(self, answer):
        return re.search("linked (" + HASH + ")", answer)[1]

    def sketch(self, name):
        got = self.step(name, lambda: {"binary": self.linked(
            self.drawn("sketch.main@main", lambda: self.garden("run", "sketch.main", "main", "client")))})
        return got["binary"]

    def text(self, name, program, where, expect):
        return self.step(name, lambda: {"binary": self.linked(
            self.said(expect, lambda: self.garden("run", program, where)))})["binary"]

    def drawing(self, visit, act=None):
        """In Home, make a drawing at the first boot and open the saved one at the others. Each
        keeps the program that made it, which Home asks init for by its source."""
        def place(label, last=True):
            def find(tree):
                hits = re.findall(BOX + '"' + re.escape(label) + '"', tree)
                if hits:
                    x, y, w, h = map(float, hits[-1 if last else 0])
                    return x + w / 2, y + h / 2
            return find

        if visit == 1:
            press(self.garden, place("New Drawing..."), "New Drawing...")
            wait(lambda: place("Cancel")(self.garden("tree")), "the name field")
            self.garden("input", *(f"key {k} {way}" for k in (46, 24, 47, 18) for way in ("down", "up")))  # cove
        else:
            select_window(self.garden, "My Garden")
            press(self.garden, place("cove", last=False), "cove")
            wait(lambda: place("Open")(self.garden("tree")), "Open")
        self.step("new drawing" if visit == 1 else "saved drawing", act or self.enter)

    def enter(self, seconds=60):
        self.garden("input", "key 28 down", "key 28 up")
        until(lambda: re.search(r"visible \S+ 512x512 image", self.garden("tree")), "the drawing", seconds)

    def edit(self, session, namespace, text, message=None):
        self.garden("src", "open", "main", session)
        self.garden("src", "put", session, namespace, stdin=text)
        if message:
            self.garden("src", "commit", session, message)

    def reopen_sketch(self, kept):
        self.drawn("sketch", lambda: self.garden("start", kept["sketch"], "sketch", "client"))

    def reopen_album(self, kept, name="album", expect="40"):
        """Its child is a program of its own. Album says so when that cannot start."""
        at = self.console.stat().st_size
        self.garden("start", kept[name], name)
        said = until(lambda: re.search(rb"album (\d+(?=\r?\n)|without encoder)", self.console.read_bytes()[at:]), "album", 60)
        if said[1] != expect.encode():
            raise RuntimeError(said[0].decode())

    def trace(self, visits):
        kept = {}
        for visit in range(1, visits + 1):
            self.row["visit"] = visit
            self.boot()
            self.drawing(visit)
            if visit > 1:
                self.step("reopen sketch", lambda: self.reopen_sketch(kept))
                self.step("reopen album", lambda: self.reopen_album(kept))
            else:
                self.edit("draft", "note", 'fn main = print "note 1\\n"\n')
            self.sketch("source sketch")
            kept["album"] = self.text("source album", "album.main", "main", "album 40")
            self.text("source preview", "note.main", "draft", f"note {visit}")
            self.edit(f"ink{visit}", "sketch.client", f"global ink int = {visit + 1}\n", f"Ink {visit}")
            kept["sketch"] = self.sketch("edit sketch")
            self.garden("src", "put", "draft", "note", stdin=f'fn main = print "note {visit + 1}\\n"\n')
            self.text("edit preview", "note.main", "draft", f"note {visit + 1}")
            self.sketch("again sketch")
            self.text("again preview", "note.main", "draft", f"note {visit + 1}")
            self.edit(f"diary{visit}", "diary", f"fn pages -> int = {visit}\n", f"Page {visit}")
            assert self.sketch("unrelated sketch") == kept["sketch"]
            for name, binary in kept.items():
                self.garden("pin", "keep/" + name, binary)
            self.garden("halt")
            self.row["disk"] = self.disk.stat().st_blocks * 512
        return kept

    def attempt(self, act):
        at = self.console.stat().st_size
        try:
            act()
            return {"result": "opened"}
        except (AssertionError, RuntimeError) as error:
            return {"result": "failed", "error": repr(error)[-300:], "texts": re.findall('"([^"]+)"', self.garden("tree")),
                    "log": self.console.read_bytes()[at:].decode(errors="replace")}

    def discard(self, kept):
        """Keep an Album made in a draft, drop the draft and restart. The encoder it starts is in no tree now."""
        self.row["visit"] = "draft kept"
        self.boot()
        self.edit("trip", "encoder", "fn main n int = exit (3 * n)\n")
        kept["trip"] = self.text("draft album", "album.main", "trip", "album 60")
        self.garden("pin", "keep/trip", kept["trip"])
        self.garden("src", "abort", "trip")
        self.garden("halt")
        self.row["visit"] = "draft gone"
        self.boot()
        self.step("reopen draft album", lambda: self.attempt(lambda: self.reopen_album(kept, "trip", "60")))
        self.garden("halt")

    def offline(self, kept):
        """No compiler, so no key either: init never asks its cache, whatever the policy. What still opens?"""
        self.row["visit"] = "installed, no compiler"
        self.boot("buildport=0")
        self.drawing(0, lambda: self.attempt(lambda: self.enter(10)))
        self.garden("halt")
        # An installed desktop without a compiler has no application management.
        # The same Home on a packaged line does (docs/running.md).
        self.row["visit"] = "line, no compiler"
        roles = ("home", "gateway", "source", "gpu", "clipboard", "fs")
        self.boot("buildport=0", *(f"{r}={i}" for i, r in enumerate(roles)),
                  *(f"_build/apps/{r}.bin" if r == "source" else f"_build/apps/{r}.g.bin" for r in roles),
                  shows="My Garden")
        self.step("reopen sketch", lambda: self.attempt(lambda: self.reopen_sketch(kept)))
        self.step("reopen album", lambda: self.attempt(lambda: self.reopen_album(kept)))
        self.garden("halt")

    def sizes(self, pinned=True):
        """Bytes by hash. A compiled binary is listed under its program's, and again under its own
        while a pin names it (docs/store.md, "The binary cache"). Leave pinned out to count each once."""
        rows = re.findall(r"binary (" + HASH + r"): (\d+) bytes; (not )?pinned", self.garden("binaries"))
        return {h[:12]: int(n) for h, n, no in rows if no or pinned}

    def stored(self):
        """The cache before and after a collection. What is left is what a pin or a slot names."""
        self.row["visit"] = "store"
        self.manage()
        before = self.sizes(pinned=False)
        self.garden("collect")
        after = self.sizes()
        self.garden("halt")
        self.write(dict(self.row, step="collect", before=before, after=after))

    def trial(self, number, policy, visits):
        begin = time.monotonic()
        self.row = dict(trial=number, policy=policy)
        self.clone(self.profile / (policy + ".img"), self.disk)
        self.row["disk"] = self.disk.stat().st_blocks * 512
        try:
            kept = self.trace(visits)
            self.discard(kept)
            self.offline(kept)
            self.stored()
            print(f"trial {number} {policy}: {time.monotonic() - begin:.0f} s, load {os.getloadavg()[0]:.0f}", flush=True)
        except Exception as error:  # A failure is a result. Say it, end this VM and go on.
            log = self.console.read_bytes()[-3000:].decode(errors="replace")
            self.write(dict(self.row, step="failed", error=repr(error)[-600:], log=log))
            print(f"trial {number} {policy} FAILED: {repr(error)[-600:]}", flush=True)
            if (self.build / (self.name + ".pid")).exists():
                self.garden("halt")


def spread(values, digits=0):
    values = sorted(values)
    return f"{statistics.median(values):.{digits}f} ({values[0]:.{digits}f} to {values[-1]:.{digits}f})"


def origins(steps):
    """Programs answered without a job of the same step, by where the result came from."""
    count = dict(boot=0, kept=0, before=0)
    for r in steps:
        for program in {p for _, p, *_ in r["lookups"]} - set(r["jobs"]):
            made, kept, use = [flags[1:] for _, p, *flags in r["lookups"] if p == program][-1]
            if use:
                count["boot" if made else "kept" if kept and r["policy"] == "kept" else "before"] += 1
    return tuple(count.values())


def table(head, rows):
    print("\n| " + " | ".join(head) + " |\n|" + "---|" * len(head))
    for row in rows:
        print("| " + " | ".join(map(str, row)) + " |")


def summary(path):
    """Tables of a run's medians and ranges. Failed trials are listed and left out."""
    rows = [json.loads(line) for line in path.read_text().splitlines()]
    base = [r for r in rows if r["step"] == "base"][0]["sizes"]
    stage = [r for r in rows if r["step"] == "stage"][0]
    print(f"The desktop from source: {len(stage['jobs'])} jobs, {stage['ms'] / 1e3:.1f} s, CPU {stage['cpu_ms'] / 1e3:.1f} s, "
          f"largest cell {stage['cell_peak_mib']:.0f} MiB")
    rows = [r for r in rows if "policy" in r]
    failed = [r for r in rows if r["step"] == "failed"]
    bad = {(r["trial"], r["policy"]) for r in failed}
    good = [r for r in rows if (r["trial"], r["policy"]) not in bad]
    print(f"{len({(r['trial'], r['policy']) for r in good})} complete trials, {len(bad)} failed, "
          f"host load {spread([r['load'] for r in good if 'load' in r])}")
    for r in failed:
        print("  failed:", r["trial"], r["policy"], r.get("visit"), r["error"][:200])
    policies = [p for p in POLICIES if any(r["policy"] == p for r in good)]
    timed = defaultdict(list)
    trials = defaultdict(list)
    for r in good:
        if "ms" in r:
            timed[r["visit"], r["step"], r["policy"]].append(r)
            trials[r["visit"], r["policy"], r["trial"]].append(r)

    def cell(these):
        jobs = "/".join(map(str, sorted({len(r["jobs"]) for r in these})))
        said = ", ".join(sorted({r["result"] for r in these if "result" in r}))
        return f"{jobs}, {spread([r['ms'] for r in these])}, {statistics.median(r['cpu_ms'] for r in these):.0f}" + (", " + said if said else "")

    table(["Boot", "Step", *(p + ": jobs, ms (range), CPU ms" for p in policies)],
          [(*key, *(cell(timed[(*key, p)]) for p in policies)) for key in dict.fromkeys((v, s) for v, s, _ in timed)])
    out = []
    for visit, policy in dict.fromkeys((v, p) for v, p, _ in trials):
        these = [t for (v, p, _), t in trials.items() if (v, p) == (visit, policy)]
        hits = sorted({origins(t) for t in these})
        out.append((visit, policy, "/".join(map(str, sorted({sum(len(r["jobs"]) for r in t) for t in these}))),
                    "; ".join(", ".join(map(str, h)) for h in hits),
                    spread([sum(r["ms"] for r in t if r["step"] != "boot") / 1e3 for t in these], 2),
                    spread([sum(r["cpu_ms"] for r in t if r["step"] != "boot") / 1e3 for t in these], 2),
                    spread([max(r["vm_peak_mib"] for r in t) for t in these]),
                    spread([max(r["cell_peak_mib"] for r in t) for t in these])))
    table(["Boot", "Policy", "Jobs", "Hits: this boot, kept, an earlier boot", "Steps after Home, s", "Their CPU, s", "VM peak, MiB", "Largest cell, MiB"], out)
    out = []
    for policy in policies:
        ends = [r for r in good if r["step"] == "collect" and r["policy"] == policy]
        made = [[n for h, n in r["before"].items() if h not in base] for r in ends]
        out.append((policy, f"{len(base)}, {sum(base.values()):,}", "; ".join(sorted({f"{len(m)}, {sum(m):,}" for m in made})),
                    "; ".join(sorted({f"{len(r['after'])}, {sum(r['after'].values()):,}" for r in ends})),
                    spread([r["disk"] / (1 << 20) for r in ends])))
    table(["Policy", "Desktop: binaries, bytes", "Made by the trace", "Left by a collection", "Disk blocks, MiB"], out)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--rounds", type=int, default=5)
    parser.add_argument("--visits", type=int, default=3)
    parser.add_argument("--policies", default=",".join(POLICIES))
    parser.add_argument("--stock", action="store_true", help="the persistent policy with init as shipped, a control")
    parser.add_argument("--out", type=Path, default=BUILD / "reuse.jsonl")
    parser.add_argument("--summary", type=Path)
    args = parser.parse_args()
    if args.summary:
        return summary(args.summary)
    policies = ["persistent"] if args.stock else args.policies.split(",")
    subprocess.run([*source.MAKE, "_build/native/measure-bedrock"], cwd=ROOT, check=True)
    runtime = source.runpy.run_path(str(ROOT / "tests/source-runtime.py"))
    # Outside the checkout, which the guest can read: a profile it can
    # reach gets a key that no later boot has.
    with (source.private_build() as build, tempfile.TemporaryDirectory() as profile, tempfile.TemporaryDirectory(dir=BUILD) as work,
          args.out.open("w") as out):
        image(build, None if args.stock else study_init(Path(work)))
        profile = Path(profile)
        with runtime["instance"](profile, build) as (name, console, garden):
            study = Study(profile, build, name, console, garden, out)
            study.install()
            for number in range(args.rounds):
                turn = number % len(policies)
                for policy in policies[turn:] + policies[:turn]:
                    study.trial(number, policy, args.visits)
    summary(args.out)


if __name__ == "__main__":
    main()
