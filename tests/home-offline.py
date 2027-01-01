#!/usr/bin/env python3
"""Reopen kept drawings in an installed Home after a restart without a compiler or network.

Run after gmake, from the root of a checkout with a short path:

    python3 tests/home-offline.py --origin _build/installed-blobs/fs.g.bin [case ...]

The origin is a filesystem that can supply Sketch's fonts (docs/running.md,
"Installed ranges with an offline origin"). It serves them once, before the
desktop is installed. Every later boot has the shipped filesystem and no
network. One fixture installs the desktop, draws two pages with one Sketch,
makes an alias and keeps the program. Each case then works on a clone of that
disk in a process of its own.
"""
import argparse
import contextlib
import hashlib
import importlib.util
import json
import mmap
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
sys.path.insert(0, str(ROOT / "tests/compiler"))
import source  # noqa: E402

sys.path.insert(0, str(ROOT / "tests"))
from desktop.recovery import caption_menu, press, select_window  # noqa: E402

ENTRY = "sketch.window.main"
OPTIONS = ("offscreen=1", "service=0", "network=0")
SERVICES = ("gateway=0", "source=1", "_build/apps/gateway.g.bin", "_build/apps/source.bin")
WHITE = b"\xff" * (512 * 512 * 3)


def walkthrough():
    """home-drawings.py's pointer and keyboard steps, on this test's instance."""
    spec = importlib.util.spec_from_file_location("home_drawings", ROOT / "tests/home-drawings.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class Desktop:
    """One installed Garden: a profile outside the share, and the image that boots it."""

    def __init__(self, profile, build):
        self.profile, self.build, self.name = profile, build, "od" + uuid.uuid4().hex[:6]
        self.console = build / (self.name + ".console")
        self.link = build / (self.name + ".store.img")
        self.link.symlink_to(profile / "disk.img")
        self.home = walkthrough()
        self.home.garden, self.home.CONSOLE, self.home.NAME = self.garden, self.console, self.name

    def garden(self, op, *args, stdin=None, ok=True):
        r = subprocess.run([self.build / "garden", op, "-n", self.name, *args], cwd=self.build.parent,
                           env=dict(os.environ, GARDEN_PROFILE=str(self.profile)), input=stdin, text=True,
                           capture_output=True, timeout=300)
        assert not ok or r.returncode == 0, (op, args, r.stdout, r.stderr)
        return r.stdout.strip()

    def log(self):
        return self.console.read_text(errors="replace")

    def jobs(self):
        return re.findall(r"native: build (\w+) \w+", self.log())

    def boot(self, *options):
        """The installed desktop, until My Garden lists its drawings."""
        begin = time.monotonic()
        self.garden("boot", *OPTIONS, *options)
        self.home.wait(r'"Blank"', 60)
        return time.monotonic() - begin

    def halt(self):
        self.garden("halt")
        log = self.log()
        assert ": fault:" not in log, log[-3000:]

    def manage(self, *act):
        """Run act on the store with no desktop."""
        self.garden("boot", *OPTIONS, *SERVICES)
        answer = self.garden(*act)
        self.halt()
        return answer

    def programs(self):
        """The hashes that init's cache lists."""
        return set(re.findall(r"binary ([a-f0-9]{64}):", self.garden("binaries")))

    def held(self, pin):
        """The editor that init holds for a revision: the hash of its bytes and their number."""
        said = self.garden("binaries")
        digest = re.search(rf"^pin offline/{pin}/[a-f0-9]{{64}}: ([a-f0-9]{{64}})$", said, re.M)[1]
        return [digest, int(re.search(rf"^binary {digest}: (\d+) bytes;", said, re.M)[1])]

    def close(self):
        with contextlib.suppress(Exception):
            if (self.build / (self.name + ".pid")).exists():
                self.garden("halt", ok=False)
        self.link.unlink(missing_ok=True)

    # In Home

    def page(self, label):
        """The active drawing's pixels."""
        self.garden("input", "move 5 5")
        time.sleep(.25)
        _, x, y = self.home.canvas()
        path = self.profile / (label + ".png")
        self.garden("shot", "-f", path)
        pixel = self.home.png(path)
        return bytes(c for j in range(y, y + 512) for i in range(x, x + 512) for c in pixel(i, j))

    def open(self, label):
        """Milliseconds from Return to the drawing's own page on the display."""
        self.home.inspect(label)
        before = self.pages()
        begin = time.perf_counter()
        self.garden("input", "key 28 down", "key 28 up")
        while not self.pages() - before:
            said = self.texts()
            assert "The saved program is unavailable." not in said and time.perf_counter() - begin < 60, said
            time.sleep(.005)
        return (time.perf_counter() - begin) * 1e3

    def refused(self, label, words):
        """Open a drawing that cannot start, and read what Home says."""
        self.home.inspect(label)
        before = self.pages()
        self.garden("input", "key 28 down", "key 28 up")
        self.home.wait(words, 30)
        assert self.pages() == before, "a drawing opened"

    def pages(self):
        return set(re.findall(r"cell/(\d+)/node/\d+ box at \S+ 512x512 [^\n]* image", self.garden("tree")))

    def texts(self):
        return re.findall(r'"([^"]+)"', self.garden("tree"))

    def available(self, label):
        """What the inspector says about keeping label's program."""
        self.home.inspect(label)
        said = self.home.wait(r'"(Available offline|Not ready offline|On demand|Program missing|Install failed|'
                              r'Not verified|Incompatible program)"')
        return said[1]

    def shot(self, out, label):
        if out:
            self.garden("shot", "-f", out / (label + ".png"))


def without_compiler(build):
    """The installed image with its compiler left out. The toolchain and the key stay as they were."""
    (build / "apps").mkdir(parents=True)
    (build / "linux").mkdir()
    for name in ("linux/Image", "apps/gateway.g.bin", "apps/source.bin"):
        shutil.copyfile(BUILD / name, build / name)
    shutil.copytree(BUILD / "Garden.app", build / "Garden.app", symlinks=True)
    (build / "garden").symlink_to("Garden.app/Contents/MacOS/garden")
    grants = (BUILD / "build-grants").read_bytes()
    assert len(grants) == 260 and grants[256:] == bytes((1, 0, 0, 0))  # carries a compiler
    (build / "grants").write_bytes(grants[:256] + bytes(4))
    rows = []
    for row in (BUILD / "initramfs.list").read_text().splitlines():
        fields = row.split()
        if fields[1] == "/compiler":
            continue
        if fields[1] == "/build-grants":
            fields[2] = str(build / "grants")
        rows.append(" ".join(fields))
    (build / "image.list").write_text("\n".join(rows) + "\n")
    with (build / "initramfs.cpio").open("wb") as out:
        subprocess.run([BUILD / "linux/gen_init_cpio", build / "image.list"], cwd=ROOT, check=True, stdout=out)
    source.sign(build)


def install(profile, origin):
    """A desktop from this checkout's source with the fonts at hand and nothing drawn."""
    with (profile / "disk.img").open("xb") as disk:
        disk.truncate(1 << 30)
    tree = profile / "src"
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns("tests", "c", ".base"))
    d = Desktop(profile, BUILD)
    try:
        d.garden("boot", *OPTIONS, "gateway=0", "source=1", "fs=2", *SERVICES[2:], origin)
        d.garden("src", "import", tree)
        pin, code = d.garden("src", "hash", "main", ENTRY).split()[:2]
        root = d.garden("src", "hash", "main", "sys.garden.main").split()[0]
        d.garden("stage", root)
        d.halt()
        d.garden("boot", *OPTIONS, *SERVICES)
        d.garden("activate", root)
        d.home.wait_console("current copied to good")
        d.home.wait('"Your first drawing"', 60)
        # Source fetches the fonts of a program that some drawing uses. They
        # stay in the filesystem's cache when the program is dropped.
        desktop = d.programs()
        d.home.name("New Drawing", "Blank")
        d.home.wait('"Radius 3"', 60)
        d.home.close_drawing()
        added = d.programs() - desktop
        assert len(added) == 2 and code in added, added
        sketch = [code, *(added - {code})]  # the editor and the view program it can start
        d.halt()
        d.garden("boot", *OPTIONS, "gateway=0", "source=1", "fs=2", *SERVICES[2:], origin)
        assert "installed" in d.garden("src", "add", pin)
        d.garden("src", "drop", pin)
        d.halt()
        return dict(pin=pin, root=root, sketch=sketch)
    finally:
        d.close()
        shutil.rmtree(tree)


def draw(profile, facts, out):
    """Two pages and an alias with one Sketch, kept offline with Home's own control."""
    d = Desktop(profile, BUILD)
    h = d.home
    try:
        d.boot()
        h.name("New Drawing", "Cove")
        h.wait('"Radius 3"', 60)
        h.stroke((30, 250), (143, 127), (226, 195), (301, 149), (468, 245))
        (profile / "Cove.rgb").write_bytes(d.page("cove"))
        h.inspect("Cove")
        h.name("Make Alias", "Shortcut")  # Home offers it while Cove is open.
        h.wait('"Shortcut"')
        select_window(d.garden, "Cove")
        h.close_drawing()
        h.name("New Drawing", "Reed")
        h.wait('"Radius 3"')
        h.stroke((60, 215), (250, 90), (440, 215), (440, 420), (60, 420))
        (profile / "Reed.rgb").write_bytes(d.page("reed"))
        h.close_drawing()
        assert d.available("Cove") == "On demand"
        d.shot(out, "on-demand")
        subprocess.run(["cp", "-Rpc", profile, profile.parent / "unkept"], check=True)
        begin = time.monotonic()
        h.click("Keep Offline")
        h.wait('"Available offline"', 60)
        facts["keep_ms"] = round((time.monotonic() - begin) * 1e3)
        d.shot(out, "kept")
        assert d.garden("src", "status", facts["pin"]).startswith("installed ")
        facts["held"] = d.held(facts["pin"])
        d.halt()
    finally:
        d.close()


def saved(profile, label):
    return (profile / (label + ".rgb")).read_bytes()


# Cases. Each gets its own clone of the fixture and returns what it measured.


def offline(d, facts, out):
    """Collect, restart with no compiler, reopen, edit, save and restart again."""
    result = {"collected": d.manage("collect")}
    d.build = d.bare
    d.relink()
    result["boot_s"] = round(d.boot(), 2)
    # Without the compiler the list names a program by its bytes, not its code.
    kept = d.programs()
    assert len(kept) >= len(facts["sketch"]) and d.held(facts["pin"]) == facts["held"]
    result["says"] = d.available("Cove")
    d.shot(out, "offline")
    assert result["says"] == d.available("Reed") == "Available offline"  # one hold for both
    before = len(d.log())
    result["first_ms"] = round(d.open("Cove"))
    assert d.page("cove") == saved(d.profile, "Cove")
    # Init checked the bytes against that hash. The drawing's two cells, the
    # editor and the view it starts from its own binary, run them.
    ran = re.findall(r"bedrock: cell \d+: \S+#0(#\d+)?, (\d+) bytes", d.log()[before:])
    assert [int(size) for _, size in ran] == [facts["held"][1]] * 2, ran
    d.shot(out, "reopened")
    d.home.stroke((90, 400), (300, 440))
    edited = d.page("edited")
    assert edited != saved(d.profile, "Cove")
    d.home.close_drawing()
    result["second_ms"] = round(d.open("Reed"))
    assert d.page("reed") == saved(d.profile, "Reed")
    d.home.close_drawing()
    assert d.jobs() == []
    d.halt()
    d.boot()
    d.home.click("Desktop", first=True)
    d.open("Shortcut")
    assert d.page("again") == edited
    assert d.jobs() == []
    assert kept <= d.programs() and d.held(facts["pin"]) == facts["held"]
    d.halt()
    return result


def unkept(d, facts, out):
    """Without Keep Offline a collection takes the programs. Home promises nothing, and nothing else opens the drawing."""
    d.manage("collect")
    d.build = d.bare
    d.relink()
    d.boot()
    d.refused("Cove", "The saved program is unavailable.")
    result = {"says": d.available("Cove")}
    assert result["says"] == "On demand" and d.jobs() == []
    d.halt()
    return result


unkept.fixture = "unkept"


def released(d, facts, out):
    """Drop the installed revision. Its programs go with the next collection, and Home says so."""
    d.garden("boot", *OPTIONS, *SERVICES)
    before = d.programs()
    assert "offline/" + facts["pin"] in d.garden("binaries")
    d.garden("src", "drop", facts["pin"])
    assert "offline/" not in d.garden("binaries")
    result = {"collected": d.garden("collect")}
    assert len(before - d.programs()) >= len(facts["sketch"])
    d.halt()
    d.boot()
    result["says"] = d.available("Cove")
    assert result["says"] == "Program missing"
    d.halt()
    return result


def copies(d, program):
    """Where the disk has the program, and its first byte there. A build leaves a copy beside the hold's until a collection."""
    trailer = b"GRNPRG4\0" + bytes.fromhex(program)
    with (d.profile / "disk.img").open("rb") as disk, mmap.mmap(disk.fileno(), 0, access=mmap.ACCESS_READ) as bytes_:
        return {m.end(): bytes_[m.end()] for m in re.finditer(re.escape(trailer), bytes_)}


def flip(d, places):
    """Change the program's first byte in places, or change it back."""
    with (d.profile / "disk.img").open("r+b") as disk:
        for at in places:
            disk.seek(at)
            byte = disk.read(1)[0]
            disk.seek(at)
            disk.write(bytes([byte ^ 1]))


def damaged(d, facts, out):
    """Damage the view's program on the disk. A good copy of the same bytes mends the hold's, nothing else opens the drawing, and Keep Offline repairs it."""
    d.build = d.bare
    d.relink()
    program, mended = facts["sketch"][1], 0
    found = copies(d, program)
    good, = set(found.values())
    for at in found:
        flip(d, [at])
        sound = list(copies(d, program).values()).count(good)
        d.boot()
        d.open("Cove")
        assert d.page("cove") == saved(d.profile, "Cove") and d.jobs() == []
        d.halt()
        mended += list(copies(d, program).values()).count(good) > sound
        if copies(d, program).get(at) == good ^ 1:  # not used again since
            flip(d, [at])
    assert len(found) == 2 and mended == 1, (found, mended)  # the hold's, not the build's
    flip(d, copies(d, program))
    d.boot()
    d.refused("Cove", "The saved program is unavailable.")
    result = {"says": d.available("Cove")}
    assert result["says"] == "Not ready offline" and d.jobs() == []
    d.shot(out, "damaged")
    d.home.click("Keep Offline")
    d.home.wait("this Garden has no compiler")
    d.shot(out, "damaged-refused")
    d.halt()
    d.build = BUILD
    d.relink()
    d.boot()
    assert d.available("Reed") == "Not ready offline"
    d.home.click("Keep Offline")
    d.home.wait('"Available offline"', 60)
    result["jobs"] = len(d.jobs())
    assert result["jobs"] == 1  # the damaged one
    d.open("Cove")
    assert d.page("cove") == saved(d.profile, "Cove")
    d.halt()
    return result


def crowded(d, facts, out):
    """Keep a drawing when its second program no longer fits under the cache's limit. The collection inside leaves the hold whole."""
    os.truncate(d.profile / "disk.img", 4 << 30)
    d.boot()
    d.open("Cove")  # Both programs are built, so that only the hold's copies are new.
    d.home.close_drawing()

    def sizes():
        return {h: int(n) for h, n in re.findall(r"^binary ([a-f0-9]{64}): (\d+) bytes", d.garden("binaries"), re.M)}

    filler = d.profile / "filler"
    programs = sizes()
    first, second = (programs[h] for h in facts["sketch"])
    room = (1 << 30) - sum(programs.values()) - max(first, second) - min(first, second) // 2  # for one of the two
    while room > 0:
        filler.write_bytes(os.urandom(min(room, 4 << 20)))
        assert "stored" in d.garden("push", filler)
        room -= filler.stat().st_size
    result = {"used_mib": sum(sizes().values()) >> 20}
    assert d.available("Cove") == "On demand"
    d.home.click("Keep Offline")
    d.home.wait('"Available offline"', 60)
    result["left_mib"] = sum(sizes().values()) >> 20
    assert result["used_mib"] == 1023 and result["left_mib"] < 64 and d.jobs() == [], result  # the hold collected
    d.halt()
    d.manage("collect")
    d.build = d.bare
    d.relink()
    d.boot()
    d.open("Cove")
    assert d.page("cove") == saved(d.profile, "Cove") and d.jobs() == []
    d.halt()
    return result


crowded.fixture = "unkept"


def full(d, facts, out):
    """Choose Keep Offline with no room on the disk for another program. The stroke still saves, and Home claims no more than it did."""
    d.boot()
    filler = d.profile / "filler"
    pushed, size = 0, 4 << 20
    while size >= 64 << 10:
        filler.write_bytes(os.urandom(size))
        if "stored" in d.garden("push", filler, ok=False):
            pushed += size
        else:
            size //= 2
    result = {"filled_mib": pushed >> 20}
    d.open("Cove")
    d.home.stroke((90, 400), (300, 440))
    edited = d.page("edited")
    d.home.close_drawing()
    assert d.available("Cove") == "On demand"
    d.home.click("Keep Offline")
    d.home.wait("there is no room left to keep it ready", 60)
    d.shot(out, "full")
    d.home.click("Cancel")
    assert d.available("Cove") == "Not ready offline"
    d.garden("collect")
    d.home.click("Keep Offline")
    d.home.wait('"Available offline"', 60)
    d.halt()
    d.manage("collect")
    d.build = d.bare
    d.relink()
    d.boot()
    d.open("Cove")
    assert d.page("again") == edited and d.jobs() == []
    d.halt()
    return result


full.fixture = "unkept"


def middle(tree, label):
    at = re.search(r'glyph-run at [^\n]*? visible ([\d.]+),([\d.]+) ([\d.]+)x([\d.]+) color \w+ "' + re.escape(label) + '"', tree)
    x, y, w, h = map(float, at.groups()) if at else (0, 0, 0, 0)
    return (x + w / 2, y + h / 2) if at else None


def replaced(d, facts, out):
    """Update Cove to a tested version of Sketch. Reed keeps its own and its hold, and each needs its own Keep Offline."""
    h = d.home
    d.boot()
    d.open("Cove")
    caption_menu(d.garden)
    h.click("Show Source")
    h.wait('"Read only"')
    h.click("sketch.client.radius")
    h.wait("then 3 else drawing.THICK")
    h.name("Customize", "Pen width")
    h.wait('"Edit Definition"')
    d.garden("src", "put", "edit-private-pen-width", "sketch.client",
             stdin="fn radius i int -> int = if i == 0 then 1 else if i == 1 then 5 else drawing.THICK\n")
    for step in ("Try Privately...", "Reload", "Try Privately...", "Try Cove"):
        h.click(step)
    h.wait('"Radius 5"', 155)
    # The trial's window is still sliding in.
    press(d.garden, lambda tree: middle(tree, "Discard..."), "Discard...")
    h.click("Discard")
    h.wait(r'\A(?![\s\S]*"Radius 5")')
    select_window(d.garden, "Cove")
    h.close_drawing()
    select_window(d.garden, "My Garden")
    h.click("Programs", first=True)
    h.click("Sketch", first=True)
    h.click("Pen width", first=True)
    h.click("Review Existing Drawings...")
    h.wait('"Update Drawings"')
    h.click("Cove")
    h.click("Update 1 Drawing")
    h.wait('"Updated 1 of 1 selected."', 155)
    h.click("Done")
    h.click("Drawings", first=True)
    result = {"cove": d.available("Cove"), "reed": d.available("Reed")}
    assert result == {"cove": "On demand", "reed": "Available offline"}
    d.available("Cove")
    d.shot(out, "replaced")
    h.click("Keep Offline")
    h.wait('"Available offline"', 60)
    d.halt()
    d.manage("collect")
    d.build = d.bare
    d.relink()
    d.boot()
    d.open("Cove")
    h.wait('"Radius 5"')
    assert d.page("cove") == saved(d.profile, "Cove")
    h.close_drawing()
    d.open("Reed")
    h.wait('"Radius 3"')
    assert d.page("reed") == saved(d.profile, "Reed") and d.jobs() == []
    d.halt()
    return result


def warm(d, facts, out):
    """The same without a collection, with the compiler there. What a reopen costs at best."""
    d.boot()
    result = {"first_ms": round(d.open("Cove")), "jobs": len(d.jobs())}
    d.halt()
    return result


def uncollected(d, facts, out):
    """Restart without the compiler and without a collection."""
    d.build = d.bare
    d.relink()
    d.boot()
    result = {"says": d.available("Cove"), "first_ms": round(d.open("Cove")), "jobs": len(d.jobs())}
    assert result["says"] == "Available offline" and result["jobs"] == 0
    assert d.page("cove") == saved(d.profile, "Cove")
    d.halt()
    return result


def collected(d, facts, out):
    """Collect and restart with the compiler there. A program that was lost is built again."""
    d.manage("collect")
    d.boot()
    result = {"says": d.available("Cove"), "first_ms": round(d.open("Cove"))}
    assert d.page("cove") == saved(d.profile, "Cove")
    result["jobs"] = len(d.jobs())
    assert result["says"] == "Available offline" and result["jobs"] == 0
    d.halt()
    return result


def keyless(d, facts, out):
    """Collect, and restart without the installation's key, as buildport=0 does. Init trusts no compiled program then, only the hold."""
    d.manage("collect")
    d.boot("buildport=0")
    result = {"says": d.available("Cove"), "first_ms": round(d.open("Cove"))}
    assert result["says"] == "Available offline"
    assert d.page("cove") == saved(d.profile, "Cove") and d.jobs() == []
    d.shot(out, "keyless")
    # This boot cannot manage init, so the hold outlives the revision until
    # the same drop on a boot that can.
    d.garden("src", "drop", facts["pin"])
    d.halt()
    d.garden("boot", *OPTIONS, *SERVICES)
    assert d.held(facts["pin"]) == facts["held"]
    d.garden("src", "drop", facts["pin"])
    assert "offline/" not in d.garden("binaries")
    d.halt()
    return result


CASES = {f.__name__: f for f in (offline, warm, uncollected, collected, unkept, released, damaged, crowded, full, replaced, keyless)}


def relink(d):
    d.link.unlink()
    d.link = d.build / (d.name + ".store.img")
    d.link.symlink_to(d.profile / "disk.img")
    d.console = d.home.CONSOLE = d.build / (d.name + ".console")


Desktop.relink = relink


def case(name, base, image, out):
    """Run one case on a clone of the fixture, in this process alone."""
    with tempfile.TemporaryDirectory() as tmp:
        profile = Path(tmp).resolve() / "p"
        subprocess.run(["cp", "-Rpc", base / getattr(CASES[name], "fixture", "kept"), profile], check=True)
        d = Desktop(profile, BUILD)
        d.bare = image
        try:
            begin = time.monotonic()
            result = CASES[name](d, json.loads((base / "facts.json").read_text()), out)
            print(json.dumps({"case": name, "s": round(time.monotonic() - begin), **result}), flush=True)
        except BaseException:
            with contextlib.suppress(Exception):
                d.shot(out, name + "-failed")
                print(name, "FAILED", d.texts()[-40:], d.log()[-1500:], file=sys.stderr, flush=True)
            raise
        finally:
            d.close()


def fixture(base, origin, out):
    base.mkdir(parents=True)
    (base / "kept").mkdir()
    facts = install(base / "kept", origin)
    draw(base / "kept", facts, out)
    facts["home"] = home_digest()
    (base / "facts.json").write_text(json.dumps(facts))
    print(json.dumps({"case": "fixture", **facts}), flush=True)


def home_digest():
    return hashlib.sha256((BUILD / "apps/home.g.bin").read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("cases", nargs="*", default=[], help=", ".join(CASES))
    parser.add_argument("--origin", help="the filesystem that supplies the fonts, for a new fixture")
    parser.add_argument("--base", type=Path, help="keep the fixture here, outside the checkout, and use it again")
    parser.add_argument("--image", type=Path, help=argparse.SUPPRESS)
    parser.add_argument("--out", type=Path, help="write screenshots here")
    parser.add_argument("--jobs", type=int, default=2, help="cases at once")
    parser.add_argument("--one", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    if args.out:
        args.out = args.out.resolve()
        args.out.mkdir(parents=True, exist_ok=True)
    if args.one:
        return case(args.cases[0], args.base, args.image, args.out)
    # The guest can read the checkout. A profile it can reach gets a key
    # that no later boot has.
    with tempfile.TemporaryDirectory(dir=BUILD) as private, tempfile.TemporaryDirectory() as tmp:
        base = (args.base or Path(tmp) / "base").resolve()
        if not base.exists():
            fixture(base, args.origin, args.out)
        # The disk runs the Home that was installed on it, not this build's.
        assert json.loads((base / "facts.json").read_text())["home"] == home_digest(), "another build made --base"
        image = Path(private) / "_build"
        without_compiler(image)
        waiting, running, failed = list(args.cases or CASES), {}, []
        while waiting or running:
            while waiting and len(running) < args.jobs:
                name = waiting.pop(0)
                process = subprocess.Popen(
                    [sys.executable, __file__, "--one", "--base", base, "--image", image, name, *(["--out", args.out] if args.out else [])])
                running[process] = name
            for process, name in list(running.items()):
                if process.poll() is not None:
                    del running[process]
                    if process.returncode:
                        failed.append(name)
            time.sleep(.1)
        assert not failed, failed


if __name__ == "__main__":
    main()
