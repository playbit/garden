"""Does a saved program keep everything it starts?

Run after gmake, from the root of a checkout with a short path:

    python3 -u tests/compiler/saved.py [case ...]

I save Album from a draft, discard the draft, collect, update Garden and start
Album offline. Its encoder starts for the first time. Every disk is a
disposable one, and an update is the same Garden with another compiler
(source.py, VERSIONS), so every build result of the first is out of its reach.
"""
import collections
from contextlib import contextmanager
import importlib.util
import mmap
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import traceback
import uuid

import source
from source import BUILD, MAC, ROOT

sys.path.insert(0, str(ROOT / "tests"))
from desktop.recovery import wait  # noqa: E402

HASH = r"[a-f0-9]{64}"
CACHE_MAX = 1 << 30  # INIT_CACHE_MAX
LABEL = "album.main@trip"
OPTIONS = ("offscreen=1", "service=0", "network=0")
# The first start only saves. The buffer makes the two compilers' encoders
# differ by a few bytes (source.py, identities).
ALBUM = '''persist saved int

fn main = {
  if saved == 0 then {
    saved = 1
    commit saved
    print "album saved\\n"
  } else if let child = spawn prog encoder.main 20 then {
    let n = try await child
    print "album " n "\\n"
  } else print "album without encoder\\n"
}
'''


# A program that never saves anything starts one that could, which has text
# of the toolchain's that its parent has not.
TWIN = '''fn main = {
  if let child = spawn prog keeper.main 20 then {
    let n = try await child
    print "album " n "\\n"
  } else print "album without encoder\\n"
}
'''
KEEPER = '''persist count int

fn main n int = {
  if n == 0 then {
    count = 1
    commit count
  }
  exit (3 * n)
}
'''


SYSTEM = '''fn main ready wchan int = {
  bedrock platform.BEDROCK
  let child = try spawn prog encoder.main 20
  print "encoder says " (try await child) "\\n"
  try send ready 1
}
'''


def encoder(k):
    return f"fn main n int = {{\n  var b = buffer int\n  push b ({k} * n)\n  exit b[0]\n}}\n"


class Garden:
    """One disposable disk and profile, and the Garden build that has them now."""
    def __init__(self, build, profile):
        self.profile, self.disk = profile, profile / "disk.img"
        self.name = "sv" + uuid.uuid4().hex[:8]
        with self.disk.open("xb") as f:
            f.truncate(512 << 20)
        self.use(build)

    def use(self, build):
        self.build, self.console = build, build / (self.name + ".console")
        link = build / (self.name + ".store.img")
        if not link.is_symlink():
            link.symlink_to(self.disk)

    def garden(self, op, *args, stdin=None, ok=True):
        r = subprocess.run([self.build / "garden", op, "-n", self.name, *args], cwd=self.build.parent,
                           env=dict(os.environ, GARDEN_PROFILE=str(self.profile)), input=stdin,
                           text=True, capture_output=True, timeout=150)
        if ok is not None:
            assert (r.returncode == 0) == ok, (op, args, r.stdout, r.stderr)
        return r.stdout.strip() if ok else r.stdout + r.stderr

    def boot(self, *options, source=True):
        roles = ["gateway"] + ["source"] * source
        self.garden("boot", *OPTIONS, *options, *(f"{r}={i}" for i, r in enumerate(roles)),
                    *(f"_build/apps/{r}.bin" if r == "source" else f"_build/apps/{r}.g.bin" for r in roles))

    def offline(self):
        """No Source, no compiler and no installation key."""
        self.boot("buildport=0", source=False)

    def halt(self):
        self.garden("halt")

    def kill(self):
        """Power off: the runner gone, and its disk free, with nothing flushed."""
        pid = int((self.build / (self.name + ".pid")).read_text())
        os.kill(pid, signal.SIGKILL)
        wait(lambda: subprocess.run(["ps", "-p", str(pid)], capture_output=True).returncode, "the runner's end")

    def close(self):
        if (self.build / (self.name + ".pid")).exists():
            self.garden("halt", ok=None)

    def said(self, act, pattern=r"album (\w+( \w+)?)"):
        at = self.console.stat().st_size
        answer = act()
        found = wait(lambda: re.search(pattern + r"\r?\n", self.console.read_bytes()[at:].decode(errors="replace")), pattern)
        return answer, found[1]

    def listing(self):
        """Every binary's size, and every pin's hash."""
        text = self.garden("binaries")
        return (dict(re.findall(r"binary (" + HASH + r"): (\d+) bytes", text)),
                dict(re.findall(r"pin (\S+): (" + HASH + ")", text)))

    def spaces(self):
        """The Spaces that belong to each store."""
        return collections.Counter(re.findall(r" owned by (\S+)", self.garden("spaces")))

    def save(self, where, expect="saved"):
        answer, said = self.said(lambda: self.garden("run", "album.main", where))
        assert said == expect, said
        return re.search("linked (" + HASH + ")", answer)[1]

    def start(self, binary, label=LABEL):
        return self.said(lambda: self.garden("start", binary, label))[1]

    def refused(self, binary, label=LABEL):
        """The refusal of a saved program with a part missing."""
        out = self.garden("start", binary, label, ok=False)
        assert "a part of it is missing" in out, out
        return out

    def export(self, name, where="main"):
        return Path(self.garden("src", "build", name, where).splitlines()[-1]).read_bytes()

    def fill(self, size):
        """Push garbage until the cache holds size bytes."""
        junk = self.profile / "junk.bin"
        for _ in range(size // (64 << 20) + 2):
            left = size - sum(map(int, self.listing()[0].values()))
            if left <= 0:
                return
            n = min(left, 64 << 20)
            junk.write_bytes((uuid.uuid4().bytes * (n // 16 + 1))[:n])
            assert "stored" in self.garden("push", junk)
        raise AssertionError("a push collected what fills the cache")

    def damage(self, wanted, others=(), copy=None):
        """Flip a byte of a page only wanted has, in every copy on disk or in one. The Garden is halted."""
        pages = [wanted[i:i + 4096].ljust(4096, b"\0") for i in range(0, len(wanted), 4096)]
        page = next(p for p in pages if any(p) and not any(p in o for o in others))
        found, at = [], 0
        with self.disk.open("r+b") as f, mmap.mmap(f.fileno(), 0) as m:
            while (at := m.find(page, at)) >= 0:
                found.append(at)
                at += 4096
            for at in found if copy is None else found[copy:copy + 1]:
                m[at + 8] ^= 1
        assert found, "the page is not on the disk"
        return len(found)


    def edit_record(self):
        """Change the saved program's record on the halted Garden's disk, or say that there is none."""
        with tempfile.TemporaryDirectory() as share:
            apps = Path(share) / "_build/apps"
            apps.mkdir(parents=True)
            subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env",
                            ROOT / "tests/fixtures/saved-record.c", share], cwd=ROOT, check=True)
            shutil.copyfile(Path(share) / "app.bin", apps / "init.bin")
            r = subprocess.run([BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
                                "console=hvc0 share=garden driver_async_probe=virtio-pci -- /garden/_build/apps/init.bin",
                                "2048", "4", "share=" + share, "disk=" + str(self.disk)],
                               env=dict(os.environ, GARDEN_BUILD_PORT="0"), cwd=ROOT, text=True, capture_output=True,
                               stdin=subprocess.DEVNULL, timeout=90)
        out = r.stdout + r.stderr
        return re.search("saved record changed|no saved record", out)[0]


@contextmanager
def fresh(build):
    # Outside the checkout, which the guest can read: a profile it can reach
    # gets a key that no later boot has.
    with tempfile.TemporaryDirectory() as profile:
        g = Garden(build, Path(profile))
        try:
            yield g
        finally:
            g.close()


def seed(g, more={}):
    """Two versions of Album: main's encoder doubles and the draft's triples."""
    tree = g.profile / "src"
    # Without tests and c the whole import stays far from the token limit.
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base", "tests", "c"))
    (tree / "album.g").write_text(ALBUM)
    (tree / "encoder.g").write_text(encoder(2))
    for name, text in more.items():
        (tree / (name + ".g")).write_text(text)
    g.garden("src", "import", tree)
    draft(g)


def draft(g):
    g.garden("src", "open", "main", "trip")
    g.garden("src", "put", "trip", "encoder", stdin=encoder(3))


def update(g, version="normal", sdk=MAC):
    """The same Garden with another compiler, which starts with a collection."""
    g.halt()
    source.image(g.build, sdk, version)
    g.boot()
    g.garden("collect")


def reworded(private):
    """The installed Source with one text of its SDK changed, which only a program with a persistent root carries."""
    old = b" is a new field with no zero value"
    for name in ("guest/sdk", "guest/frozen.bin", "linker/runtime.bin", "target.bin"):
        out = private / "native" / name
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_bytes((MAC.parent / name).read_bytes().replace(old, old.upper()))
    return private / "native/guest"


def album(build):
    """The request itself."""
    source.image(build, MAC, "frozen")
    with fresh(build) as g:
        g.boot()
        seed(g)
        saved = g.save("trip")
        cache = g.spaces().most_common(1)[0][0]  # init's store has the most Spaces
        g.garden("src", "abort", "trip")
        g.garden("collect")
        update(g)
        binaries, pins = g.listing()
        assert pins["app/" + LABEL] == saved and saved in binaries, (binaries, pins)
        print("  kept", len(binaries), "binaries,", sum(map(int, binaries.values())), "bytes", flush=True)
        g.halt()
        g.offline()
        said = g.start(saved)
        assert said == "60", f"album {said}"
        # The last release gives everything back but what Album itself saved.
        g.garden("unpin", "app/" + LABEL)
        g.halt()
        g.boot()
        g.garden("collect")
        assert g.listing() == ({}, {}) and not g.spaces()[cache], (g.listing(), cache, g.garden("spaces"))


def twins(build):
    """Two builds of one program have the same bytes and start different children."""
    source.image(build, MAC, "frozen")
    with fresh(build) as g:
        g.boot()
        seed(g, {"twin": TWIN, "keeper": KEEPER})
        code = re.findall(HASH, g.garden("src", "hash", "main", "twin.main"))[1]
        assert g.start(code, "first") == "60"
        one, first = g.listing()[1]["app/first"], g.export("keeper.main")
        update(g, "frozen", reworded(build.parent))
        assert g.start(code, "second") == "60"
        two, second = g.listing()[1]["app/second"], g.export("keeper.main")
        assert one == two and first != second, ("the two builds are not twins", one, two, first == second)
        g.garden("collect")
        g.halt()
        g.damage(second, [first])
        g.offline()
        g.refused(two, "second")   # Never the other build's child.
        g.refused(two, "second")
        assert g.start(one, "first") == "60"
        # The same bytes put it right. Different ones do not.
        push = g.profile / "push.bin"
        push.write_bytes(first)
        g.garden("push", push)
        g.refused(two, "second")
        push.write_bytes(second)
        g.garden("push", push)
        assert g.start(two, "second") == "60"
        # What both share stays until the second is released too.
        g.halt()
        g.boot()
        g.garden("unpin", "app/first")
        g.garden("collect")
        assert two in g.listing()[0]
        g.halt()
        g.offline()
        assert g.start(two, "second") == "60"


def interrupted(build):
    """Power off around the save: the name has the whole program or is not there."""
    source.image(build, MAC, "frozen")
    with fresh(build) as g:
        g.boot()
        seed(g)
        g.export("encoder.main", "trip")
        g.export("album.main", "trip")
        g.halt()
        base = g.profile / "base.img"
        subprocess.run(["cp", "-c", g.disk, base], check=True)
        kept, whole = [], None
        for part in (None, .5, .7, .8, .85, .9, .95, 1, 1.1):
            subprocess.run(["cp", "-c", base, g.disk], check=True)
            g.boot()
            with subprocess.Popen([build / "garden", "run", "-n", g.name, "album.main", "trip"], cwd=build.parent,
                                  env=dict(os.environ, GARDEN_PROFILE=str(g.profile)), text=True,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as p:
                at = time.monotonic()
                if part:
                    time.sleep(part * whole)
                else:
                    p.wait()
                    whole = time.monotonic() - at
                g.kill()
                answered = "linked" in p.communicate()[0]
            g.offline()
            pin = g.listing()[1].get("app/" + LABEL)
            assert pin or not answered, "a save that was answered is gone"
            if pin:
                # The count can be on disk or not. Either way it runs.
                said = g.start(pin)
                assert (said if said != "saved" else g.start(pin)) == "60", said
            kept.append(bool(pin))
            g.halt()
        print("  saved after each power-off:", kept, flush=True)
        assert kept[0] and not all(kept), "no power-off came before the save"


def full(build):
    """A full device refuses a new save, keeps the old one, and takes a repair after a collection."""
    source.image(build, MAC, "frozen")
    with fresh(build) as g:
        g.boot()
        seed(g)
        saved, encoded = g.save("trip"), g.export("encoder.main", "trip")
        g.halt()
        g.damage(encoded, [])
        g.boot()
        g.refused(saved)
        junk = g.profile / "junk.bin"
        stored = 0
        for size in (64 << 20, 8 << 20, 1 << 20, 1 << 16):
            while True:
                junk.write_bytes(uuid.uuid4().bytes * (size // 16))
                out = g.garden("push", junk, ok=None)
                if "stored" not in out:
                    break
                stored += 1
        repair = g.profile / "encoder.bin"
        repair.write_bytes(encoded)
        out = g.garden("push", repair, ok=None)
        if "stored" not in out:
            g.refused(saved)
            print("  the full device refused the repair:", out.strip().splitlines()[-1][:80], flush=True)
        g.garden("run", "album.main", "main", ok=None)
        assert g.listing()[1]["app/" + LABEL] == saved
        g.garden("collect")
        wait(lambda: any(w in g.garden("push", repair, ok=None) for w in ("stored", "held")), "room for the repair")
        assert stored > 6 and g.start(saved) == "60"


@contextmanager
def other(variable):
    """A private build of the checkout the variable names, which is built and may be of another version."""
    if variable not in os.environ:
        print("  skipped: no", variable, flush=True)
        yield None
        return
    tree = Path(os.environ[variable]).resolve()
    spec = importlib.util.spec_from_file_location("other_source", tree / "tests/compiler/source.py")
    there = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(there)
    shutil.copyfile(there.BUILD / "apps/source.bin", there.MAC / "frozen.bin")
    os.chdir(tree)
    with there.private_build() as build:
        there.image(build, there.MAC, "frozen")
        os.chdir(ROOT)
        yield build


def rollback(build):
    """An older Garden collects a saved program's store, and the program is still there after it."""
    source.image(build, MAC, "frozen")
    with other("GARDEN_OLDER") as older, fresh(build) as g:
        if not older:
            return
        # An older Garden's own pins: no record says what they kept.
        g.use(older)
        g.boot()
        seed(g)
        legacy = g.save("trip")
        code = re.findall(HASH, g.garden("src", "hash", "trip", "album.main"))[1]
        assert g.start(code, "bycode") == "saved"
        g.halt()
        g.use(build)
        g.boot()
        g.garden("collect")
        binaries, pins = g.listing()
        assert pins["app/" + LABEL] == legacy and pins["app/bycode"] == code, (binaries, pins)
        # The new Garden saves the program of the old pins, whose bytes the
        # older one has to find where it left them.
        assert g.start(code, "shared") == "saved"
        assert g.listing()[1]["app/shared"] == legacy, "GARDEN_OLDER has another compiler, so nothing is shared"
        g.garden("run", "album.main", "main")
        new = g.listing()[1]["app/album.main@main"]
        g.garden("src", "abort", "trip")
        g.garden("collect")
        g.garden("pin", "late", new)  # Only the saved copy is left, so the pin makes one.
        g.garden("collect")
        g.halt()
        for _ in range(2):  # Back, forward and back again.
            g.use(older)
            g.boot()
            assert "deleted" in g.garden("collect")
            assert new in g.listing()[0], "the older Garden lacks what a late pin names"
            jobs = g.console.read_bytes().count(b"native: build ")
            assert g.start(code, "bycode") == "60"  # As before the update.
            assert g.console.read_bytes().count(b"native: build ") == jobs, "the old pin's program was built again"
            g.halt()
            g.use(build)
            g.offline()
            said = g.start(new, "album.main@main")
            assert (said if said != "saved" else g.start(new, "album.main@main")) == "40", said
            g.halt()


def crowded(build):
    """A save that has to collect for room leaves an older Garden all that its pin names."""
    source.image(build, MAC, "frozen")
    with other("GARDEN_OLDER") as older, fresh(build) as g:
        if not older:
            return
        os.truncate(g.disk, 4 << 30)
        g.use(older)
        g.boot()
        seed(g)
        legacy = g.save("trip")
        code = re.findall(HASH, g.garden("src", "hash", "trip", "album.main"))[1]
        room = CACHE_MAX - len(g.export("album.main", "trip")) - len(g.export("encoder.main", "trip")) // 2
        g.halt()
        g.use(build)
        g.boot()
        g.fill(room)
        assert g.start(code, "shared") == "saved"
        assert sum(map(int, g.listing()[0].values())) < 64 << 20, "the save did not collect"
        g.halt()
        g.use(older)
        g.boot()  # Offline it finds no child, saved programs or not.
        assert legacy in g.listing()[0], "the older Garden lost what its pin names"
        assert g.start(legacy) == "60"


def staged(build):
    """A stage that has to collect for room leaves an older Garden every binary of the slot."""
    source.image(build, MAC, "frozen")
    with other("GARDEN_OLDER") as older, fresh(build) as g:
        if not older:
            return
        os.truncate(g.disk, 4 << 30)
        g.boot()
        seed(g)
        g.save("main")
        g.garden("collect")  # Only the saved copies are left.
        parts = {"gateway": g.export("album.main"), "source": g.export("encoder.main")}
        line = {role: source.digest(binary).hex() for role, binary in parts.items()}
        for role, binary in ("bedrock", BUILD / "bedrock"), ("init", BUILD / "apps/init.bin"):
            line[role] = re.search(HASH, g.garden("push", binary))[0]
        gateway, encoded = map(len, parts.values())
        g.fill(CACHE_MAX - gateway - encoded // 2)  # Room for one of the two.
        assert "trial" in g.garden("stage", *(f"{role}={digest}" for role, digest in line.items()))
        assert sum(map(int, g.listing()[0].values())) < 64 << 20, "the stage did not collect"
        g.halt()
        g.use(older)
        g.boot()
        kept = g.listing()[0]
        assert all(source.digest(p).hex() in kept for p in parts.values()), "the older Garden lost a part of the slot"


def mended(build):
    """A mend that has to collect for room keeps the older copy of each part whose own is gone."""
    source.image(build, MAC, "frozen")
    with fresh(build) as g:
        os.truncate(g.disk, 4 << 30)
        g.boot()
        seed(g)
        saved = g.save("trip")
        parts = [g.export("album.main", "trip"), g.export("encoder.main", "trip")]
        g.garden("src", "abort", "trip")
        g.halt()
        for part in parts:
            assert g.damage(part, parts[:parts.index(part)], copy=1) == 2  # The save's, as the next start shows.
        g.boot()
        for part in parts:  # Its first reader drops it.
            assert "corrupt cache entry" in g.garden("start", source.digest(part).hex(), "reader", ok=None)
        g.fill(CACHE_MAX - len(parts[0]) // 2)
        assert g.start(saved) == "60"
        assert sum(map(int, g.listing()[0].values())) < 64 << 20, "the mend did not collect"


def spare(build):
    """A binary that a pin by hash and a saved program both keep is on disk twice. Either copy mends the other."""
    source.image(build, MAC, "frozen")
    with other("GARDEN_OLDER") as older, fresh(build) as g:
        g.boot()
        seed(g)
        encoded = g.export("encoder.main", "trip")
        keep = source.digest(encoded).hex()
        cache = g.spaces().most_common(1)[0][0]
        saved = g.save("trip")
        g.garden("pin", "keep", keep)
        g.garden("src", "abort", "trip")
        g.garden("collect")
        spaces = g.spaces()[cache]
        push = g.profile / "encoder.bin"
        push.write_bytes(encoded)
        for mend in ("start", "push", "pin"):
            for copy in (0, 1):
                g.halt()
                assert g.damage(encoded, copy=copy) == 2, "not on disk twice"
                g.boot()
                g.garden("collect")  # Before anything has read the damaged copy.
                if mend == "push":
                    assert "stored" in g.garden("push", push), copy
                elif mend == "pin":  # It gives an older Garden a copy that is whole.
                    g.garden("unpin", "keep")
                    g.garden("pin", "keep", keep)
                assert g.start(saved) == "60", (mend, copy)
                if mend == "start":
                    g.garden("push", push)  # The copy that no start reads.
                g.garden("collect")
                assert g.spaces()[cache] == spaces, "a copy lost, or a Space without an entry"
        g.halt()
        assert g.damage(encoded) == 2
        g.boot()
        g.refused(saved)
        assert "stored" in g.garden("push", push) and g.start(saved) == "60"
        g.garden("collect")
        assert g.spaces()[cache] == spaces, "the push gave back one copy of two"
        if older:
            g.halt()
            g.use(older)
            g.boot()
            assert keep in g.listing()[0]
            g.garden("unpin", "keep")
            g.garden("collect")
            g.halt()
            g.use(build)
            g.offline()
            assert g.start(saved) == "60"
            g.halt()
            g.boot()
        else:
            g.garden("unpin", "keep")
        g.garden("unpin", "app/" + LABEL)
        g.garden("collect")
        assert g.listing() == ({}, {}) and not g.spaces()[cache], (g.listing(), g.garden("spaces"))


def unread(build):
    """A collection before a start has read a damaged copy leaves the other, whichever it is. No pin names the encoder."""
    for copy in (0, 1):
        source.image(build, MAC, "frozen")
        with fresh(build) as g:
            g.boot()
            seed(g)
            saved, encoded = g.save("trip"), g.export("encoder.main", "trip")
            g.garden("src", "abort", "trip")
            g.halt()
            assert g.damage(encoded, copy=copy) == 2, "not on disk twice"
            g.boot()
            for _ in range(2):
                g.garden("collect")
            g.halt()
            g.offline()
            assert g.start(saved) == "60", copy
            g.halt()
            g.boot()
            g.garden("collect")
            assert len(g.listing()[0]) == 3, "the damaged start left other than the two programs and their runtime"
            g.garden("unpin", "app/" + LABEL)
            g.garden("collect")
            assert g.listing() == ({}, {})


def blobs(build):
    """A save of the same program again reads the copy of its blobs, which nothing had."""
    source.image(build, MAC, "frozen")
    shader = (ROOT / "src/std/paint.wgsl").read_bytes()
    name = re.search('SHADER str = blob "([^"]+)"', (ROOT / "src/std/paint.g").read_text())[1]
    with fresh(build) as g:
        g.boot()
        seed(g, {"album": f'const TEXT str = blob "{name}"\n' + ALBUM.replace("saved == 0", "saved == 0 && TEXT.len > 0")})
        saved = g.save("trip")
        g.garden("collect")
        g.halt()
        g.damage(shader)
        g.boot()
        assert g.save("trip", "60") == saved
        g.halt()
        g.offline()
        assert g.start(saved) == "60", "a save left the damaged blobs"


def record(build):
    """A damaged record stops every collection until its name is released or saved anew, and a released one goes."""
    source.image(build, MAC, "frozen")
    with fresh(build) as g:
        g.boot()
        seed(g)
        saved = g.save("trip")
        code = re.findall(HASH, g.garden("src", "hash", "trip", "album.main"))[1]
        cache = g.spaces().most_common(1)[0][0]
        for repair in ("save", "unpin"):
            g.halt()
            assert g.edit_record() == "saved record changed"
            g.boot()
            before = g.listing()[0]
            assert "nothing was deleted: the record" in g.garden("collect", ok=False)
            assert g.listing()[0] == before, "a refused collection deleted something"
            _, said = g.said(lambda: g.refused(saved), r"(has a damaged record)[^\r\n]*")
            assert said
            g.halt()
            g.offline()  # Nothing can build its code here, and the record says why.
            _, said = g.said(lambda: g.refused(code), r"(has a damaged record)[^\r\n]*")
            assert said
            g.halt()
            g.boot()
            if repair == "save":
                assert g.save("trip", "60") == saved
                g.garden("collect")
                assert g.start(saved) == "60"
        g.garden("unpin", "app/" + LABEL)
        g.garden("collect")
        assert g.listing() == ({}, {}) and not g.spaces()[cache], (g.listing(), g.garden("spaces"))
        g.halt()
        assert g.edit_record() == "no saved record", "the release left the record"


def large(build):
    """A program that starts too many others runs, and the answer says that it is not saved whole."""
    source.image(build, MAC, "frozen")
    with fresh(build) as g:
        g.boot()
        count = 16  # With its own that is one more than a record holds.
        many = "".join(f"fn part{i} n int = exit (n + {i})\n\n" for i in range(count))
        many += "fn main = {\n  var sum = 0\n" + "".join(
            f"  if let child = spawn prog part{i} 1 then sum = sum + (try await child)\n" for i in range(count))
        seed(g, {"many": many + '  print "album " sum "\\n"\n}\n'})
        answer, said = g.said(lambda: g.garden("run", "many.main", "main"))
        assert said == str(count + sum(range(count))) and "could not be saved whole" in answer, (said, answer)
        code = re.findall(HASH, g.garden("src", "hash", "main", "many.main"))[1]
        assert "could not be saved whole" in g.garden("start", code, "many")
        answer = g.garden("run", "album.main", "trip")
        assert "saved whole" not in answer, answer


def capped(build):
    """Without room for the copy that an older Garden reads, a push of what a saved program has is no failure."""
    source.image(build, MAC, "frozen")
    with fresh(build) as g:
        os.truncate(g.disk, 4 << 30)
        g.boot()
        seed(g)
        saved, encoded = g.save("trip"), g.export("encoder.main", "trip")
        g.garden("src", "abort", "trip")
        g.garden("collect")
        parts = set(g.listing()[0])
        g.fill(CACHE_MAX - len(encoded) // 2)
        for n, junk in enumerate(set(g.listing()[0]) - parts):
            g.garden("pin", f"junk{n}", junk)
        push = g.profile / "encoder.bin"
        push.write_bytes(encoded)
        assert "held already" in g.garden("push", push)
        g.halt()
        g.damage(encoded)
        g.boot()
        g.refused(saved)
        assert "stored" in g.garden("push", push)
        assert g.start(saved) == "60"


def slots(build):
    """An older Garden's root starts the encoder too. It still boots after Album was saved, and after its release."""
    source.image(build, MAC, "frozen")
    with other("GARDEN_OLDER") as older, fresh(build) as g:
        if not older:
            return
        g.use(older)
        g.boot()
        bedrock = (older / "grants").read_bytes()[:32].hex()
        shutil.copyfile(Path(os.environ["GARDEN_OLDER"]) / "_build/bedrock", older / "bedrock")  # for stage
        seed(g, {"platform": f'const BEDROCK str = "{bedrock}"\n', "system": SYSTEM})
        root = re.findall(HASH, g.garden("src", "hash", "main", "system.main"))[0]
        assert f"trial: root {root}" in g.garden("stage", root)
        g.halt()

        def act(*acts):
            g.use(build)
            g.boot()
            for op, *args in acts:
                g.garden(op, *args)
            g.halt()
            g.use(older)
            log = g.garden("boot", "console=1", "buildport=0", "system=" + root)
            assert "encoder says 40" in log and "init: G root ready" in log, log[-2500:]

        act(("run", "album.main", "main"), ("collect",))
        act(("unpin", "app/album.main@main"), ("collect",))


def runtime(build):
    """A later Garden's Bedrock embeds another runtime than the one the program is linked against."""
    source.image(build, MAC, "frozen")
    with other("GARDEN_RUNTIME") as later, fresh(build) as g:
        if not later:
            return
        embedded = (BUILD / "cell-runtime.h").read_text()
        assert embedded != (Path(os.environ["GARDEN_RUNTIME"]) / "_build/cell-runtime.h").read_text(), "one runtime"
        g.boot()
        seed(g)
        saved = g.save("trip")
        g.garden("src", "abort", "trip")
        g.halt()
        g.use(later)
        g.boot()
        g.garden("collect")  # The rows of the first Garden's compiler go.
        cache, before = g.spaces().most_common(1)[0]
        g.garden("pin", "late", saved)
        g.garden("collect")
        assert g.spaces()[cache] == before + 2, "the pin has no binary and runtime that an older Garden finds"
        artifact = (MAC.parent / "linker/runtime.bin").read_bytes()
        for copy in range(3):  # Two are in use. A deleted one can still be on the disk.
            g.halt()
            g.damage(artifact, copy=copy)
            g.boot()
            g.garden("unpin", "late")
            g.garden("collect")
            assert g.start(saved) == "60", copy
            g.garden("collect")
            assert g.spaces()[cache] == before
            g.garden("pin", "late", saved)
        g.garden("unpin", "late")
        g.garden("collect")
        assert g.spaces()[cache] == before
        g.halt()
        g.offline()
        assert g.start(saved) == "60"
        g.halt()
        g.use(build)
        g.offline()
        assert g.start(saved) == "60"
        g.halt()
        # Damage to the runtime shows on the Garden that has to read it.
        push = g.profile / "runtime.bin"
        push.write_bytes(artifact)
        for mend in ("save", "push", "run"):
            g.damage(artifact)
            if mend == "save":  # Its own Garden runs the program without reading the artifact.
                g.use(build)
                g.boot()
                draft(g)
                assert g.save("trip", "60") == saved
                g.garden("src", "abort", "trip")
                g.halt()
                g.use(later)
                g.offline()
                assert g.start(saved) == "60", "a save left the damaged runtime"
                g.halt()
                continue
            g.use(later)
            g.offline()
            g.refused(saved)
            said = f"is saved without its runtime {source.digest(artifact).hex()}"
            wait(lambda: said in g.console.read_text(errors="replace"), said)
            if mend == "push":
                assert "stored" in g.garden("push", push)
            else:
                g.halt()
                g.use(build)  # Its own program again, from the source.
                g.boot()
                draft(g)
                assert g.save("trip", "60") == saved
                g.halt()
                g.use(later)
                g.offline()
            assert g.start(saved) == "60", mend
            g.halt()


CASES = {f.__name__: f for f in (album, twins, interrupted, full, rollback, crowded, staged, mended, spare, unread, record, blobs, large, capped, slots, runtime)}


def main():
    names = sys.argv[1:] or list(CASES)
    source.prepare("guest-compiler")
    shutil.copyfile(BUILD / "apps/source.bin", MAC / "frozen.bin")
    failed = []
    for name in names:
        with source.private_build() as build:
            try:
                CASES[name](build)
                print("PASS", name, flush=True)
            except (AssertionError, RuntimeError, subprocess.TimeoutExpired) as error:
                failed.append(name)
                traceback.print_exc()
                print("FAIL", name, repr(error)[-1500:], flush=True)
    sys.exit(bool(failed))


if __name__ == "__main__":
    main()
