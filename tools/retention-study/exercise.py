#!/usr/bin/env python3
"""Compare collection from selections with today's. Run from the repo root after gmake full."""
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from hashlib import sha256
from pathlib import Path
import argparse
import importlib.util
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import time
from uuid import uuid4

sys.path.insert(0, "tools")
from blobid import blob_id

BUILD = Path("_build")
STUDY = Path("tools/retention-study")
MUSIC = Path("tools/share-study/music")
CONTROL, CANDIDATE, IGNORE_LIVE = range(3)
MEMORY, SYNCED, BATCH, NOW = 1, 2, 3, 4
CURRENT, GOOD, TRIAL, PREVIOUS = range(4)
SLOT, HOLD, BYTES, SHAPE = range(4)
RELEASE, UNREGISTERED = 1, 2
OPS = ("put stage activate confirm clear grant row pin unpin hold unhold collect convert "
       "inventory start finish spoil cut").split()


def digest(data):
    return sha256(data).digest()


def code(image):
    assert image[-140:-132] == b"GRNPRG4\0"
    return image[-132:-100]


class Plan:
    """The steps of one bare boot, in owner.c's encoding."""

    def __init__(self):
        self.data = b""

    def step(self, op, payload=b"", arg=0):
        self.data += struct.pack("<IIII", OPS.index(op) + 1, arg, len(payload), 0)
        self.data += payload + bytes(-len(payload) % 16)
        return self

    def put(self, *images):
        for image in images:
            self.step("put", image)
        return self

    def named(self, op, name, payload=b"", arg=0):
        return self.step(op, name.encode().ljust(240, b"\0") + payload, arg)

    def grant(self, toolchain, gateway=None):
        names = (toolchain or bytes(32)) + (code(gateway) if gateway else bytes(32))
        return self.step("grant", names, int(bool(toolchain)))

    def row(self, toolchain, image, children=()):
        edges = b"".join(b"\1" + code(c) for c in children)
        return self.step("row", code(image) + toolchain + digest(image)
                         + struct.pack("<II", len(image), len(children)) + edges)

    def collect(self, mode=CANDIDATE):
        return self.step("collect", arg=mode).step("inventory")


@dataclass(frozen=True)
class Choice:
    """One exact selection: the oracle's view and the header a slot holds."""
    images: tuple      # in discovery order
    masks: tuple
    catalog: bytes = b""

    def header(self, lab, root=b""):
        rows = [(code(i), digest(i)) for i in self.images]
        if self.catalog:
            rows.append((digest(self.catalog),) * 2)
        table = b"".join(p + b for p, b in rows)
        direct = struct.pack(f"<{len(rows)}H", *self.masks, *([0] if self.catalog else []))
        # Only a system names a source root, Bedrock and init.
        fixed = digest(root) + digest(lab.rock) + digest(lab.init) if root else bytes(96)
        count = struct.pack("<I", len(rows))
        has = bytes([bool(self.catalog)])
        binding = digest(b"GRDNBOOT4" + fixed + count + table + has + direct)
        head = struct.pack("<8sIIIIQQ", b"GRDNSLOT", 4, 1, 0, 0, 0, 0) + fixed + count + binding
        head += direct.ljust(32, b"\0") + has
        return head.ljust(256, b"\0") + table.ljust(1024, b"\0")

    def bytes(self):
        return {digest(i) for i in (*self.images, *([self.catalog] if self.catalog else []))}


class Lab:
    def __init__(self, tmp, measure):
        self.tmp, self.measure, self.serial, self.records = tmp, measure, 0, []
        rock = BUILD / "bedrock"
        if measure:
            subprocess.run(["gmake", "-s", "-f", "Makefile", "-f", "tests/start/retained.mk",
                            "retained-io", "OUT=" + str(tmp)], check=True)
            rock = tmp / "bedrock"
        self.rock = rock.read_bytes()
        # No Source, compiler, SDK or build grant in any boot of this image.
        listing = tmp / "study.list"
        listing.write_text(f"""dir /dev 0755 0 0
nod /dev/console 0600 0 0 c 5 1
dir /proc 0755 0 0
dir /garden 0755 0 0
file /cell {BUILD}/cell-launcher 0755 0 0
file /system-assets {BUILD}/system-assets 0444 0 0
file /init {rock} 0755 0 0
""")
        with (tmp / "study.cpio").open("wb") as out:
            subprocess.run([BUILD / "linux/gen_init_cpio", listing], stdout=out, check=True)
        self.owner()
        self.programs()

    def compile(self, source, out):
        out.mkdir(exist_ok=True)
        subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env", source, out], check=True)
        return (out / "app.bin").read_bytes()

    def owner(self):
        text = Path("apps/init.c").read_text()
        for old, new in [
                ("    int64_t r = mark_cache(s, t);\n", "    int64_t r = study_mark(s, t);\n"),
                ("            r = n > 0 ? sweep_delete(s, (uint32_t)n) : n;\n",
                 "            r = n > 0 ? sweep_delete(s, (uint32_t)n) : n;\n            study_batch();\n"),
                ("    init_data = cell_root();\n", "    init_data = cell_root();\n    study();\n")]:
            assert text.count(old) == 1, old
            text = text.replace(old, new)
        d = self.tmp / "owner"
        d.mkdir()
        (d / "init.c").write_text(text)
        shutil.copy(STUDY / "owner.c", d)
        self.init = self.compile(d / "owner.c", d)
        path = self.tmp / "_build/apps/init.bin"
        path.parent.mkdir(parents=True)
        path.write_bytes(self.init)

    def programs(self):
        tree = self.tmp / "src"
        shutil.copytree(MUSIC, tree)
        for path in (Path("src/sys/platform.g"), Path("src/prelude.g"), STUDY / "second.g",
                     STUDY / "trip.g"):
            shutil.copy(path, tree)

        names = ("player", "exporter", "gain", "tone", "second", "trip")
        subprocess.run([sys.executable, "-B", "tools/programs.py", "--build", self.tmp, "--inputs",
                        BUILD / "native", "--tree", tree, *(f"{n}.main={n}.bin" for n in names)], check=True)
        made = [(self.tmp / (n + ".bin")).read_bytes() for n in names]
        self.player, self.exporter, self.gain, self.tone, self.second, self.trip = made
        # The packed union that staging makes of the root's one public blob.
        public = (BUILD / "system-assets").read_bytes()
        count, = struct.unpack_from("<Q", public, 8)
        at = 16 + 40 * count
        for size, blob in struct.iter_unpack("<Q32s", public[16:at]):
            if size == 78776:
                font = public[at:at + size]
                assert blob_id(font) == blob
            at += 64 if size >> 63 else size
        self.catalog = struct.pack("<8sQQ", b"GRNSYS3", 1, len(font)) + blob_id(font) + font

    def worker(self, tag):
        """The same P with other bytes, as another toolchain could give it."""
        old = b"export worker: visit "
        new = f"export worker {tag} run: ".encode()
        assert self.exporter.count(old) == 1 and len(new) == len(old)
        image = self.exporter.replace(old, new)
        assert code(image) == code(self.exporter) and image != self.exporter
        return image

    def music(self, tag):
        # player -> tone, exporter. exporter -> tone, gain.
        return Choice((self.player, self.tone, self.worker(tag), self.gain), (0b110, 0, 0b1010, 0))

    def app(self, n):
        """Music Box as an unrelated app: its own two programs, the shared two."""
        def own(image, salt):
            return image[:-132] + digest(b"%d %d" % (n, salt)) + image[-100:]
        return Choice((own(self.player, 0), self.tone, own(self.exporter, 1), self.gain),
                      (0b110, 0, 0b1010, 0))

    def system(self, tag):
        """A root that starts Music Box."""
        return Choice((self.trip, self.player, self.tone, self.worker(tag), self.gain),
                      (0b10, 0b1100, 0, 0b10100, 0))

    def other(self):
        return Choice((self.second, self.tone), (0b10, 0), self.catalog)

    def garbage(self, n, tag=0):
        return [b"unrelated %d %d" % (tag, i) + bytes(200000) for i in range(n)]

    def disk(self, name):
        path = self.tmp / (name + ".img")
        with path.open("xb") as f:
            f.truncate(256 << 20)
        return path

    def clone(self, disk, name):
        path = self.tmp / (name + ".img")
        subprocess.run(["cp", "-c", disk, path], check=True)
        return path

    def boot(self, disk, plan=None, *markers, words="", cut=False, tag=""):
        """One VM. A plan runs under the bare owner, none boots the slots."""
        try:
            return self.once(disk, plan, *markers, words=words, cut=cut, tag=tag)
        except EarlyStall as error:
            print("retried:", error, flush=True)
            return self.once(disk, plan, *markers, words=words, cut=cut, tag=tag)

    def once(self, disk, plan, *markers, words, cut, tag):
        self.serial += 1
        tag = f"{self.serial:03}-{disk.stem}-{tag}".replace(" ", "-")
        line = words
        if plan is not None:
            path = self.tmp / (tag + ".bin")
            # Any cell binary carries the plan. Its header has to claim room for it.
            head = bytearray(self.tone + bytes(-len(self.tone) % 16))
            struct.pack_into("<Q", head, 8, 32)
            path.write_bytes(head + plan.data + struct.pack("<Q", len(plan.data)))
            line = f"first=1 -- /garden/{path.name} /garden/_build/apps/init.bin"
        cmd = [BUILD / "vzrun", BUILD / "linux/Image", self.tmp / "study.cpio",
               "console=hvc0 share=garden driver_async_probe=virtio-pci " + line, "1024", "2",
               f"share={self.tmp}", f"disk={disk}", "timeout=90"]
        env = dict(os.environ, GARDEN_BUILD_PORT="0", GARDEN_PROFILE=str(self.tmp))
        log = self.tmp / (tag + ".log")
        with log.open("wb") as out, subprocess.Popen(cmd, env=env, stdout=out, stderr=out) as vm:
            try:
                until = time.monotonic() + 100
                while vm.poll() is None and time.monotonic() < until:
                    if cut and b"study cut" in log.read_bytes():
                        break
                    time.sleep(.02)
            finally:
                if vm.poll() is None:
                    vm.kill()
        text = log.read_text(errors="replace").replace("\r", "")
        if "before Bedrock was up" in text:
            raise EarlyStall(tag)  # Linux stopped before anything opened the disk
        done = "study cut" in text if cut else vm.returncode == 0
        assert done and "cc-service:" not in text and ": fault:" not in text, (tag, text[-3500:])
        assert cut or plan is None or "study done" in text, (tag, text[-3500:])
        for marker in markers:
            assert marker in text, (tag, marker, text[-3500:])
        return Run(text)


class Run:
    def __init__(self, text):
        self.text = text
        self.collections = [tuple(map(int, m)) for m in re.findall(
            r"study collect (\d+) result (-?\d+) ns (\d+)", text)]
        self.marked = [tuple(map(int, m)) for m in re.findall(
            r"study marked (\d+) keys (\d+) bytes in (\d+) ns", text)]
        self.refused = re.findall(r"refused: (.*)", text)
        pages = re.search(r"store pages read (\d+) written (\d+)", text)
        self.pages = tuple(map(int, pages.groups())) if pages else None
        free = re.search(r"(\d+) of \d+ pages free", text)
        self.free = int(free[1]) if free else None
        pool = re.search(r"bedrock: pool: (\d+) KiB of the host's", text)
        self.pool = int(pool[1]) if pool else None
        self.inventories, now = [], []
        for line in text.splitlines():
            if m := re.search(r"study (holds|pin|record) (\S+) (\S+)", line):
                now.append(m.groups())
            elif m := re.search(r"study rows (\d+)", line):
                held = {bytes.fromhex(a): int(b) for k, a, b in now if k == "holds"}
                names = {(k, a): b for k, a, b in now if k != "holds"}
                self.inventories.append((held, names, int(m[1])))
                now = []

    def held(self, i=-1):
        return set(self.inventories[i][0])


class EarlyStall(Exception):
    pass


def equal(got, want, why):
    assert got == want, (why, "lost", [h.hex()[:8] for h in want - got],
                         "kept", [h.hex()[:8] for h in got - want])


def release(lab):
    """Every kind of owner names its own worker and shares the rest."""
    foundation = {digest(lab.rock), digest(lab.init)}
    m = {name: lab.music(tag) for name, tag in zip(
        ("previous", "good", "current", "trial", "app", "offline"), "123456")}
    owners = {name: c.bytes() for name, c in m.items()}
    for name in ("previous", "good", "current", "trial", "app", "offline", "live"):
        owners.setdefault(name, set())
    owners["live"] = owners["second"] = lab.other().bytes()

    def setup():
        plan = Plan().put(lab.rock, lab.init, lab.player, lab.tone, lab.gain, lab.second, lab.catalog)
        plan.put(*(c.images[2] for c in m.values())).put(*lab.garbage(20))
        for name in ("previous", "good"):
            h = m[name].header(lab, name.encode())
            plan.step("stage", h).step("activate", h[40:72]).step("confirm")
        h = m["current"].header(lab, b"current")
        plan.step("stage", h).step("activate", h[40:72]).step("stage", m["trial"].header(lab, b"trial"))
        plan.named("hold", "app/music", m["app"].header(lab))
        plan.named("hold", "offline/music", m["offline"].header(lab))
        plan.named("hold", "offline/second", lab.other().header(lab))
        plan.named("hold", "app/second", lab.other().header(lab))
        return plan.named("start", "app/second").named("unhold", "app/second").collect()

    drop = {
        "previous": lambda p: p.step("clear", arg=PREVIOUS), "good": lambda p: p.step("clear", arg=GOOD),
        "current": lambda p: p.step("clear", arg=CURRENT), "trial": lambda p: p.step("clear", arg=TRIAL),
        "app": lambda p: p.named("unhold", "app/music"),
        "offline": lambda p: p.named("unhold", "offline/music"),
        "second": lambda p: p.named("unhold", "offline/second"),
        "live": lambda p: p.named("finish", "app/second")}
    orders = [["previous", "good", "current", "trial", "app", "offline", "second", "live"],
              ["live", "second", "offline", "app", "trial", "current", "previous", "good"]]

    def one(number):
        plan = setup()
        for name in orders[number]:
            drop[name](plan).collect()
        disk, kept = lab.disk(f"release{number}"), lab.disk(f"kept{number}")
        run = lab.boot(disk, plan, tag="release")
        left = set(owners)
        for i, name in enumerate([None, *orders[number]]):
            left.discard(name)
            want = set().union(*(owners[n] for n in left))
            if left & {"previous", "good", "current", "trial"}:
                want |= foundation
            equal(run.held(i), want, (orders[number][:i], name))
        assert not run.held() and all(r >= 0 for _, r, _ in run.collections)
        # The pages come back too. Compare with the same disk before any release.
        lab.boot(kept, setup().named("finish", "app/second"), tag="kept")
        # A boot walks what the last one retired and commits. The next one counts at its open.
        settle = Plan().step("inventory").put(b"x")
        full, empty = [[lab.boot(d, settle, tag="settle") for _ in range(2)][1] for d in (kept, disk)]
        body, freed = sum(full.inventories[0][0].values()), (empty.free - full.free) * 4096
        assert freed >= body > 0 and len(empty.held()) == 1, (freed, body)
        return (f"order {number + 1}: {len(owners)} owners released in turn, "
                f"{body} bytes gone and {freed} back in the store")

    return [lambda: one(0), lambda: one(1)]


def comparison(lab):
    """Clones of one disk under today's walk and the candidate's, with 1 and 32 apps."""
    t1, t2 = digest(b"T1"), digest(b"T2")

    def seed(count):
        slot, apps = lab.music("1"), [lab.app(i) for i in range(count)]
        waste = lab.garbage(24)
        plan = Plan().put(lab.rock, lab.init, *slot.images, *waste).grant(t1)
        plan.row(t1, lab.tone).row(t1, lab.gain)
        for a in apps:
            player, tone, worker, gain = a.images
            plan.put(player, worker).row(t1, player, (tone, worker)).row(t1, worker, (tone, gain))
        for i in range(8):  # what a few updates leave behind
            for program in (lab.second, lab.trip, lab.gain, lab.tone):
                plan.row(digest(b"T-%d" % i), program)
        h = slot.header(lab, b"root")
        plan.step("stage", h).step("activate", h[40:72]).step("confirm")
        for i, a in enumerate(apps):
            plan.named("pin", f"app/{i}", code(a.images[0]))
        plan.named("pin", "keep", digest(waste[0])).step("inventory")
        pins = lab.disk(f"pins{count}")
        everything = lab.boot(pins, plan, tag="seed").inventories[-1][0]
        # Convert in a boot of its own. Collections below all start with a cold cache.
        records = lab.clone(pins, f"records{count}")
        turn = lab.boot(records, Plan().grant(t2).step("convert"), tag="convert")
        fixed = slot.bytes() | {digest(lab.rock), digest(lab.init), digest(waste[0])}
        kept = fixed.union(*(a.bytes() for a in apps))

        def note(name, run, held):
            # After result, ns and marks: bytes reclaimed, store pages read and
            # written, and the KiB of host memory Bedrock's pool holds.
            lab.records.append((f"{count} apps, {name}", *(run.collections or [("", "", "")])[-1][1:],
                                *(run.marked or [("", "", "")])[-1],
                                sum(everything.values()) - sum(held.values()), *(run.pages or ()), run.pool))

        note("convert", turn, everything)

        def one(name, disk, plan, want):
            copy = lab.clone(disk, f"run-{uuid4().hex[:8]}")
            run = lab.boot(copy, plan, tag=name)
            # Look in a second boot, so the first reads only what its plan needs.
            held = lab.boot(copy, Plan().step("inventory"), tag="after").inventories[-1][0]
            equal(set(held), set(want), name)
            note(name, run, held)
            return f"{count} apps, {name}: {[r for _, r, _ in run.collections]} {run.refused}"

        def collect(mode, toolchain=None):
            return Plan().grant(toolchain).step("collect", arg=mode)

        return [
            ("idle", pins, Plan().grant(None), everything),
            ("today, same compiler", pins, collect(CONTROL, t1), kept),
            # The slot names the shared children, so they stay. The apps' own workers go.
            ("today, compiler replaced", pins, collect(CONTROL, t2), fixed),
            ("today, no compiler", pins, collect(CONTROL), everything),
            ("idle, converted", records, Plan().grant(None), everything),
            ("candidate, P pins", pins, collect(CANDIDATE), everything),
            ("candidate, no compiler", records, collect(CANDIDATE), kept)], one

    jobs = []
    for count in (1, 32):
        cases, one = seed(count)
        jobs += [lambda one=one, c=c: one(*c) for c in cases for _ in range(5 if lab.measure else 1)]
    return jobs


def recovery(lab):
    """Real boots with no compiler: a first start after collection, then a return."""
    a, b = lab.system("A"), lab.system("B")
    disk = lab.disk("recovery")
    stage = lambda c, name: Plan().put(lab.rock, lab.init, *c.images).step(
        "stage", c.header(lab, name)).step("activate", c.header(lab, name)[40:72])
    foundation = {digest(lab.rock), digest(lab.init)}

    def one():
        plan = stage(a, b"A").grant(digest(b"T1")).row(digest(b"T1"), lab.player, (lab.tone, lab.exporter))
        run = lab.boot(disk, plan.put(*lab.garbage(3)).grant(None).collect(), tag="seed")
        equal(run.held(), a.bytes() | foundation, "A alone")
        assert run.inventories[-1][2] == 0, "the replaced compiler's rows are gone"
        run = lab.boot(disk, None, "Music Box: play 1 note 440", tag="A")
        assert "export worker" not in run.text
        run = lab.boot(disk, stage(b, b"B").collect(), tag="choose")
        equal(run.held(), a.bytes() | b.bytes() | foundation, "current B, good A")
        lab.boot(disk, None, "Music Box: play 2", "export worker B run: 1", "Music Box: export 880", tag="B")
        # A now survives only through the previous header.
        run = lab.boot(disk, Plan().step("clear", arg=TRIAL).collect(), tag="collect")
        equal(run.held(), a.bytes() | b.bytes() | foundation, "previous A")
        # Init installs previous and restarts, all within this run.
        lab.boot(disk, None, "previous build installed in current", "Music Box: play 3",
                 "export worker A run: 2", words="system=previous", tag="return")
        lab.boot(disk, None, "Music Box: play 4", "export worker A run: 3", tag="A again")
        return "delayed exporter first ran after collection and reboot, previous returned A"

    return [one]


def applications(lab):
    a, b, s = lab.music("A"), lab.music("B"), lab.other()

    def choices():
        """One entry's bytes, two workers, both named, each start its own."""
        disk = lab.disk("choices")
        plan = Plan().put(*a.images, *b.images).named("hold", "app/a", a.header(lab))
        plan.named("hold", "offline/b", b.header(lab)).collect()
        for name in ("app/a", "offline/b"):
            plan.named("start", name).named("finish", name)
        run = lab.boot(disk, plan, tag="first")
        equal(run.held(), a.bytes() | b.bytes(), "both choices")
        assert "export worker" not in run.text
        plan = Plan().named("start", "app/a").named("finish", "app/a").named("start", "offline/b")
        plan.named("finish", "offline/b").named("unhold", "app/a").collect()
        plan.named("start", "offline/b").named("finish", "offline/b")
        run = lab.boot(disk, plan, tag="offline")
        assert re.findall(r"export worker (\w) run: (\d)", run.text) == [("A", "1"), ("B", "1"), ("B", "2")]
        equal(run.held(), b.bytes(), "only B")
        return "same entry bytes, two workers, each choice started its own after an offline reboot"

    def live():
        """The store's copy and the running Program are separate holds."""
        disk = lab.disk("live")
        plan = Plan().put(*s.images, s.catalog).named("hold", "app/second", s.header(lab))
        plan.named("start", "app/second").named("unhold", "app/second").collect().collect(IGNORE_LIVE)
        run = lab.boot(disk, plan.named("finish", "app/second"), "second: tone 440, font 78776", tag="live")
        equal(run.held(0), s.bytes(), "live")
        assert not run.held(1)
        return "a live cell's delayed child starts from Bedrock's Image with no stored copy"

    def pending():
        disk = lab.disk("pending")
        seed = Plan().put(*s.images, s.catalog).named("hold", "app/second", s.header(lab)).step("inventory")
        lab.boot(disk, seed, tag="seed")
        bare = lab.clone(disk, "pending-bare")
        plan = Plan().named("start", "app/second", arg=RELEASE).step("inventory")
        run = lab.boot(disk, plan.named("finish", "app/second").collect(), "second: tone 440", tag="held")
        equal(run.held(0), s.bytes(), "pending")
        assert not run.held()
        plan = Plan().named("start", "app/second", arg=RELEASE | UNREGISTERED).step("inventory")
        run = lab.boot(bare, plan, "study open failed", tag="bare")
        assert not run.held()
        return "a release and collection inside an open keeps a registered start, refuses an unregistered one"

    return [choices, live, pending]


def interruptions(lab):
    a, b = lab.music("A"), lab.music("B")

    def publication():
        disk = lab.disk("publication")
        seed = Plan().put(*a.images).named("hold", "app/music", a.header(lab)).step("inventory")
        old = lab.boot(disk, seed, tag="seed").inventories[-1][1]
        out = []
        for name, plan, new in [
                ("bytes", Plan().put(*b.images).step("cut", arg=NOW), False),
                ("record", Plan().put(*b.images).step("cut", arg=MEMORY)
                 .named("hold", "app/music", b.header(lab)), False),
                ("synced", Plan().put(*b.images).step("cut", arg=SYNCED)
                 .named("hold", "app/music", b.header(lab)), True)]:
            copy = lab.clone(disk, "publication-" + name)
            lab.boot(copy, plan, cut=True, tag="cut")
            run = lab.boot(copy, Plan().step("inventory").collect(), tag="after")
            want = (b if new else a)
            named = run.inventories[0][1][("record", "app/music")]
            assert (named != old[("record", "app/music")]) == new
            assert named == want.header(lab)[140:172].hex()
            equal(run.held(), want.bytes(), name)
            out.append(f"{name} -> {'new' if new else 'old'}")
        return "power lost in publication: " + ", ".join(out)

    def collection():
        disk = lab.disk("collection")
        waste = lab.garbage(40)
        plan = Plan().put(*a.images, *waste).named("hold", "app/music", a.header(lab)).step("inventory")
        lab.boot(disk, plan, tag="seed")
        lab.boot(disk, Plan().step("cut", arg=BATCH).collect(), cut=True, tag="cut")
        run = lab.boot(disk, Plan().step("inventory").collect(), tag="after")
        left = run.held(0) - a.bytes()
        assert a.bytes() <= run.held(0) and 0 < len(left) < len(waste), len(left)
        equal(run.held(), a.bytes(), "retry")
        return f"power lost in collection: {len(waste) - len(left)} of {len(waste)} gone, the retry finished"

    return [publication, collection]


def refusals(lab):
    a, trial = lab.music("A"), lab.music("T")
    waste = lab.garbage(4)
    disk = lab.disk("refusals")
    seed = Plan().put(lab.rock, lab.init, *a.images, trial.images[2], *waste)
    seed.step("stage", trial.header(lab, b"trial")).named("hold", "app/music", a.header(lab))
    everything = lab.boot(disk, seed.step("inventory"), tag="seed").held()
    clean = everything - {digest(w) for w in waste}
    raw = b"native" + bytes(100000)
    name = "app/music".encode().ljust(240, b"\0")
    cases = {
        "none": (Plan(), None),
        "slot": (Plan().step("spoil", arg=SLOT), ""),  # production's own check, before any mark
        "record": (Plan().step("spoil", name, HOLD), "a selection does not validate"),
        "shape": (Plan().step("spoil", name, SHAPE), "a hold of an unknown shape"),
        "worker": (Plan().step("spoil", digest(a.images[2]), BYTES), "bytes a root names are missing"),
        "P pin": (Plan().named("pin", "app/old", code(lab.player)), "a pin names no selection"),
        "B pin": (Plan().named("pin", "app/old", digest(lab.player)), "a pin names no selection"),
        "absent pin": (Plan().named("pin", "x", digest(b"absent")), "a pin names no selection"),
    }

    def one(label):
        plan, why = cases[label]
        copy = lab.clone(disk, "refusals-" + label.replace(" ", "-"))
        run = lab.boot(copy, plan.step("inventory").collect(), tag="refuse")
        if why is None:
            equal(run.held(), clean, label)
            return "refusal control: the valid disk collects"
        assert run.collections[-1][1] < 0 and run.refused == ([why] if why else []), (
            label, run.collections, run.refused)
        equal(run.held(), run.held(0), label)
        exits = {"slot": Plan().step("clear", arg=TRIAL), "P pin": Plan().named("unpin", "app/old"),
                 "B pin": Plan().named("unpin", "app/old"), "absent pin": Plan().named("unpin", "x")}
        plan = exits.get(label, Plan().named("unhold", "app/music"))
        run = lab.boot(copy, plan.collect(), tag="repair")
        assert run.collections[-1][1] >= 0 and not run.refused
        assert not run.held() & {digest(w) for w in waste}
        return f"refused, nothing deleted: {label}. Releasing that name collects"

    return [lambda label=label: one(label) for label in cases]


def conversion(lab):
    t1, t2, t3 = (digest(t) for t in (b"T1", b"T2", b"T3"))
    a, b, s = lab.music("A"), lab.music("B"), lab.other()

    def rows(plan, toolchain, choice):
        plan.row(toolchain, lab.player, (lab.tone, lab.exporter))
        plan.row(toolchain, choice.images[2], (lab.tone, lab.gain))
        return plan.row(toolchain, lab.tone).row(toolchain, lab.gain)

    def seeded(name, *choices):
        disk = lab.disk("convert-" + name)
        plan = Plan().grant(t1).put(*a.images, *b.images)
        for toolchain, choice in choices:
            rows(plan, toolchain, choice)
        lab.boot(disk, plan.named("pin", "app/music", code(lab.player)).step("inventory"), tag="seed")
        return disk

    def case(name, active, want, *choices):
        disk = seeded(name, *choices)
        plan = Plan().grant(active).step("convert").grant(None).collect()
        run = lab.boot(disk, plan, tag="convert")
        if want:
            equal(run.held(), want.bytes(), name)
            assert ("record", "app/music") in run.inventories[-1][1]
            assert ("pin", "app/music") not in run.inventories[-1][1]
        else:
            assert run.collections[-1][1] < 0
            equal(run.held(), a.bytes() | b.bytes(), name)
        return f"P pin, {name}: {'its selection' if want else 'refused, nothing deleted'}"

    def bytes_pin():
        """A linked start pins B. That fixes the entry, so T follows from it."""
        disk = lab.disk("convert-linked")
        entry = lab.second
        plan = Plan().grant(t1).put(*s.images).row(t1, entry, (lab.tone,)).row(t1, lab.tone)
        plan.named("pin", "app/second", digest(entry)).step("inventory")
        lab.boot(disk, plan, tag="seed")
        # Its row exists but nothing can check it. The bytes alone would lose the child.
        run = lab.boot(lab.clone(disk, "convert-linked-bare"), Plan().step("convert").collect(), tag="bare")
        assert run.collections[0][1] < 0 and run.held() == s.bytes() - {digest(s.catalog)}
        today = lab.clone(disk, "convert-linked-today")
        run = lab.boot(today, Plan().grant(t1).collect(CONTROL), tag="today")
        equal(run.held(), {digest(entry)}, "today keeps the entry alone")
        run = lab.boot(disk, Plan().grant(t2).step("convert").grant(None).collect()
                       .named("start", "app/second").named("finish", "app/second"),
                       "second: tone 440, font 78776", tag="convert")
        assert run.held() > {digest(entry), digest(lab.tone)} and len(run.held()) == 3
        return "linked B pin: today loses its child, conversion keeps child and asset and starts offline"

    def bytes_choice():
        """Two rows of one P. The pinned bytes say which of them ran."""
        disk = lab.disk("convert-by-bytes")
        c = Choice((lab.worker("B"), lab.tone, lab.gain), (0b110, 0, 0))
        plan = Plan().grant(t1).put(*a.images, *b.images)
        rows(rows(plan, t1, a), t3, b).named("pin", "app/worker", digest(c.images[0]))
        run = lab.boot(disk, plan.grant(t2).step("convert").grant(None).collect(), tag="convert")
        equal(run.held(), c.bytes(), "by bytes")
        return "B pin, two older compilers: the selection with those bytes"

    def alone(tag, image):
        """An app loaded by its bytes. No row ever named it and it binds no child."""
        disk = lab.disk("convert-" + tag)
        plan = Plan().put(image, *lab.garbage(3)).named("pin", "app/tone", digest(image)).step("convert")
        run = lab.boot(disk, plan.collect().named("unhold", "app/tone").collect(), tag="alone")
        equal(run.held(0), {digest(image)}, tag)
        assert ("record", "app/tone") in run.inventories[0][1] and not run.held(1)
        return "B pin, no row and no compiler: those bytes alone"

    def downgrade():
        disk = lab.disk("downgrade")
        plan = Plan().put(*a.images).named("hold", "app/music", a.header(lab)).collect()
        run = lab.boot(disk, plan.grant(t1).collect(CONTROL), tag="old")
        equal(run.held(0), a.bytes(), "candidate")
        assert not run.held(1)
        return "HAZARD: today's collector ignores a record and deletes what only it names"

    return [
        lambda: case("active compiler", t1, a, (t1, a), (t3, b)),
        lambda: case("one older compiler", t2, a, (t1, a)),
        lambda: case("two older compilers", t2, None, (t1, a), (t3, b)),
        lambda: case("two older compilers that agree", t2, a, (t1, a), (t3, a)),
        lambda: case("no compiler grant", None, None, (t1, a)),
        bytes_pin, bytes_choice, lambda: alone("loaded", lab.tone), downgrade]


def requirements(lab):
    """A runtime outside Bedrock, and the row service admission reads."""
    def runtime():
        out = subprocess.check_output(["gmake", "-s", "runtime-app", "APP=tests/hello.c",
                                       "RUNTIME_SRC=" + str(lab.tmp / "mem.c")], text=True)
        d = Path(out.splitlines()[-1])
        assert d.parent == BUILD and d.name.startswith("runtime-app.")
        app, needed = (d / "app.bin").read_bytes(), (d / "runtime.bin").read_bytes()
        shutil.rmtree(d)
        assert app[24:56] == digest(needed)
        disk = lab.disk("runtime")
        plan = Plan().put(app, needed, *lab.garbage(2)).named("pin", "native", digest(app)).collect()
        plan.step("spoil", digest(needed), BYTES).collect()
        run = lab.boot(disk, plan, tag="runtime")
        equal(run.held(0), {digest(app), digest(needed)}, "runtime")
        assert run.collections[1][1] < 0 and run.refused == ["a runtime is missing"]
        # The same for a slot whose programs name that runtime.
        player, tone = (i[:24] + digest(needed) + i[56:] for i in (lab.player, lab.tone))
        c = Choice((player, tone), (0b10, 0))
        plan = Plan().put(lab.rock, lab.init, player, tone, needed, *lab.garbage(2))
        run = lab.boot(lab.disk("slot-runtime"), plan.step("stage", c.header(lab, b"r")).collect(), tag="slot")
        equal(run.held(), c.bytes() | {digest(i) for i in (lab.rock, lab.init, needed)}, "slot runtime")
        return "a runtime Bedrock does not embed is kept with its app or slot, and refused when missing"

    def foundation():
        """A slot carries its own Bedrock, so its programs may need that one's runtime."""
        def other(image):
            return image[:24] + digest(b"another runtime") + image[56:]
        c = Choice((other(lab.player), other(lab.tone)), (0b10, 0))
        disk = lab.disk("foundation")
        plan = Plan().put(lab.rock, lab.init, *c.images, *lab.garbage(2))
        plan.step("stage", c.header(lab, b"other")).collect()
        plan.named("hold", "app/other", c.header(lab)).collect()
        run = lab.boot(disk, plan, tag="foundation")
        equal(run.held(0), c.bytes() | {digest(lab.rock), digest(lab.init)}, "foundation")
        assert run.collections[1][1] < 0 and run.refused == ["a runtime is missing"]
        return "a slot may need the runtime of its own Bedrock, a named app may not"

    def admission():
        gateway = (BUILD / "apps/gateway.g.bin").read_bytes()
        t = digest(b"T1")
        c = Choice((lab.player, gateway), (0b10, 0))
        disk = lab.disk("admission")
        plan = Plan().put(lab.rock, lab.init, *c.images).grant(t, gateway)
        plan.row(t, gateway).row(t, lab.player, (gateway,))
        plan.step("stage", c.header(lab, b"services")).collect().step("clear", arg=TRIAL).collect()
        run = lab.boot(disk, plan, tag="admission")
        assert [i[2] for i in run.inventories] == [1, 0]
        return "a named service keeps its authenticated row, no other row is a root"

    text = Path("cell/runtime/mem.c").read_text()
    assert text.count("? -1 : 1;")
    (lab.tmp / "mem.c").write_text(text.replace("? -1 : 1;", "? -1 : 7;"))
    return [runtime, foundation, admission]


def installed(lab):
    """A disk that Source, the compiler and production init wrote."""
    spec = importlib.util.spec_from_file_location("share_study", MUSIC.parent / "exercise.py")
    share = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(share)

    def one():
        work = lab.tmp / "installed"
        work.mkdir()
        a = share.Machine(work, "retain")
        share.archive(a, "local", {})
        tree = work / "src"
        shutil.copytree(MUSIC, tree)
        shutil.copy("src/sys/platform.g", tree)
        shutil.copy("src/prelude.g", tree)
        with a.services():
            share.prepare(a, tree)
            gain = tree / "gain.g"
            gain.write_text(gain.read_text().replace("reply 2", "reply 3"))
            header, images = share.prepare(a, tree)
            # An app a person loads. Production pins its bytes as app/<label>.
            share.garden(a, "load", BUILD / "tests/hello.g.bin")
        copy = lab.clone(a.disk, "installed-copy")
        with a.services():
            share.garden(a, "collect")
            today, _ = share.inventory(a)
        before = lab.boot(copy, Plan().step("inventory"), tag="before").inventories[-1]
        run = lab.boot(copy, Plan().collect().step("convert").collect(), tag="collect")
        assert run.collections[0][1] < 0 and run.refused == ["a pin names no selection"]
        assert any(k == "record" for k, _ in run.inventories[-1][1])
        held, _, rows = run.inventories[-1]
        equal(set(held), set(today), "the disk production collected")
        assert {digest(i) for i in images.values()} < set(held) and before[2] > rows == 0
        a.disk.unlink()
        shutil.copyfile(copy, a.disk)
        for visit, sample in ((1, None), (2, 1320)):
            share.check_play(a.direct("local", "system=" + header[40:72].hex()), visit, sample)
        return (f"an installed disk: {len(before[0])} binaries and {before[2]} rows to "
                f"{len(held)} and {rows}, the set production keeps, and its own init still boots it")

    return [one]


GROUPS = {f.__name__: f for f in (
    release, comparison, recovery, applications, interruptions, refusals, conversion, requirements,
    installed)}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("groups", nargs="*", choices=[[], *GROUPS], help="default all")
    parser.add_argument("--measure", action="store_true", help="count store pages with a test-only Bedrock")
    parser.add_argument("--jobs", type=int, default=3)
    args = parser.parse_args()
    if not __debug__:
        sys.exit("Run with Python assertions enabled")
    start = time.monotonic()
    with tempfile.TemporaryDirectory(dir=BUILD.resolve(), prefix="retention-") as scratch:
        lab = Lab(Path(scratch), args.measure)
        with ThreadPoolExecutor(args.jobs) as pool:
            made = [f for name in args.groups or GROUPS for f in GROUPS[name](lab)]
            running = [pool.submit(f) for f in made]
            for job in running:
                print(job.result(), flush=True)
        for record in lab.records:
            print(*record, sep=" | ")
    print(f"retention study passed, {lab.serial} boots in {time.monotonic() - start:.0f} s")
