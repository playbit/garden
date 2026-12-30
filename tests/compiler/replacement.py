"""Replace the installed compiler and recover, on one offline profile. Run after gmake.

One disk and one cache key see four selections of Source, compiler and support
objects. A is the installed one. In turn the compiler alone changes, then the
support objects alone, then a compiler that cannot read Source's request takes
its place, and A returns. A change costs one job for each program and form,
exported or linked with a runtime. A repeat or a restart costs none. An image
with a working compiler that its manifest does not name does not boot. A
program from the host's Clang shares the saved count.

What each selection must produce comes from the minimal VM (tools/native-build.py),
which has no part in the installed build.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

import batch
import seed
import source
from source import BUILD, MAC, ROOT, digest

WORK = Path("_build/native/replacement")
REORDERED = MAC.with_name("reordered")
APP = "probe.main"
# The edited compiler has one instruction for 42 where the installed one has another.
PROBE = '''persist count int

fn main = {
  count = count + 1
  commit count
  var kept = buffer int
  push kept 42
  loop {
    print "TEXT visit " count " of " kept[0] "\\n"
    std.time.sleep 100ms
  }
}
'''
BOOT = ("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
        "_build/apps/gateway.g.bin", "_build/apps/source.bin")


def probe(text):
    return PROBE.replace("TEXT", text)


def prepare():
    """The edited compiler, and what each selection makes of the edited probe."""
    source.prepare("guest-reordered")
    shutil.rmtree(WORK, ignore_errors=True)
    tree = WORK / "src"
    tree.mkdir(parents=True)
    for child in (ROOT / "src").iterdir():
        if child.name != ".base":
            (tree / child.name).symlink_to(child)
    (tree / "probe.g").write_text(probe("edited"))
    subprocess.run([*source.MAKE, "guest-control", f"CONTROL={WORK}"], check=True)

    path, old, new = seed.MOVZ
    compiler = WORK / "compiler"
    shutil.copytree(batch.SEED / "src", compiler)
    text = (compiler / path).read_text()
    assert text.count(old) == 1
    (compiler / path).write_text(text.replace(old, new))
    built = batch.build(WORK / "edited", ["batch.main", batch.COMPILER], tree=compiler)
    (WORK / "compiler.bin").write_bytes(built[batch.COMPILER + ".bin"])
    edited = batch.image(WORK / "edited.cpio", WORK / "edited/batch.main.bin")

    # The driver finds its three inputs by these names.
    inputs = WORK / "inputs"
    (inputs / "guest").mkdir(parents=True)
    (inputs / "guest/sdk").symlink_to(REORDERED / "sdk")
    for name in ("target.bin", "linker"):
        (inputs / name).symlink_to(MAC.parent / name)
    options = {"installed": (), "compiler": ("--image", edited), "support": ("--inputs", inputs)}
    with ThreadPoolExecutor() as pool:
        jobs = {name: pool.submit(batch.build, WORK / "out" / name, [APP], *more, tree=tree)
                for name, more in options.items()}
        expected = {name: job.result()[APP + ".bin"] for name, job in jobs.items()}
    assert len(set(expected.values())) == len(expected), "two selections build the same probe"
    return expected


class Profile:
    """One disk, cache key and label through every selection."""

    def __init__(self, runtime, build, console, garden, expected):
        self.hash, self.wait = runtime["HASH"], runtime["wait"]
        self.build, self.console, self.garden, self.expected = build, console, garden, expected
        self.visit = 0
        self.page = None

    def select(self, version, sdk=MAC):
        self.tool = source.image(self.build, sdk, version)
        self.garden(*BOOT)
        print(version, sdk.name, self.tool.hex(), flush=True)
        return self.tool

    def restart(self):
        self.garden("halt")
        self.garden(*BOOT)

    def code(self, snapshot):
        return re.findall(self.hash, self.garden("src", "hash", snapshot, APP))[1]

    def jobs(self, act, tool, count, snapshot="trial"):
        """Run act and check that count compilers started, all for this program."""
        code = self.code(snapshot)
        at = self.console.stat().st_size
        answer = act()

        def started():
            return re.findall(rb"native: (build|runtime)(?: (\w+) (\w+))?\r", self.console.read_bytes()[at:])

        # The answer can arrive before the last lines of the console.
        self.wait(lambda: len(started()) >= count, f"{count} jobs")
        assert started() == [(b"build", code.encode(), tool.hex().encode())] * count, self.console.read_bytes()[-1500:]
        return answer

    def export(self, name, miss):
        """Build the edited probe without starting it. Its bytes tell the selections apart."""
        path = self.jobs(lambda: self.garden("src", "build", APP, "trial"), self.tool, int(miss))
        assert Path(path.splitlines()[-1]).read_bytes() == self.expected[name], name

    def seen(self, text, at):
        self.visit += 1
        line = f"{text} visit {self.visit} of 42"
        self.wait(lambda: line.encode() in self.console.read_bytes()[at:], line)

    def run(self, snapshot, text, miss):
        """Start the program and check its text, its saved count and the job it took."""
        linked = digest(b"garden-link-v1" + self.tool + bytes.fromhex(self.page))
        at = self.console.stat().st_size
        answer = self.jobs(lambda: self.garden("start", APP, "edit", "runtime=" + self.page, "at=" + snapshot),
                           linked, int(miss), snapshot)
        binary = re.search(f"linked ({self.hash})", answer)[1]
        self.seen(text, at)
        print(text, "visit", self.visit, binary, "miss" if miss else "hit", flush=True)
        return binary

    def start(self, binary, text):
        """Start a retained binary, which takes no compiler."""
        at = self.console.stat().st_size
        self.garden("start", binary, "edit")
        self.seen(text, at)
        assert b"native: " not in self.console.read_bytes()[at:]

    def pins(self, **pins):
        listing = self.garden("binaries")
        for label, binary in pins.items():
            assert f"pin {label.replace('_', '/')}: {binary}" in listing, (label, listing)
        return listing


def exercise(profile, runtime, build, expected):
    with runtime["instance"](profile, build) as (_, console, garden):
        p = Profile(runtime, build, console, garden, expected)

        # A: build, save work, edit and restart.
        a = p.select("frozen")
        with tempfile.TemporaryDirectory(dir=profile) as tmp:
            tree = Path(tmp) / "src"
            shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
            (tree / "probe.g").write_text(probe("first"))
            garden("src", "import", tree)
        p.page = garden("src", "runtime")
        p.wait(lambda: b"native: runtime" in console.read_bytes(), "the runtime's job on the console")
        original = p.run("main", "first", True)
        garden("pin", "rollback", original)
        garden("src", "open", "main", "trial")
        garden("src", "put", "trial", "probe", stdin=probe("edited"))
        first, edited = p.code("main"), p.code("trial")
        assert first != edited
        mine = p.run("trial", "edited", True)
        p.export("installed", True)
        # The same program from the host's Clang opens the same saved count.
        control = (WORK / "probe.bin").read_bytes()
        assert control[-140:] == expected["installed"][-140:] and control != expected["installed"]
        garden("push", ROOT / WORK / "probe.bin")
        p.start(digest(control).hex(), "edited")
        p.restart()
        assert p.run("trial", "edited", False) == mine
        p.export("installed", False)
        parts = [(build / name).read_bytes() for name in ("apps/source.bin", "compiler.bin")]
        garden("halt")

        # B: another compiler and the same Source, target and support objects.
        b = p.select("edited")
        now = [(build / name).read_bytes() for name in ("apps/source.bin", "compiler.bin")]
        assert now[0] == parts[0] and now[1] != parts[1] and b != a
        assert p.code("trial") == edited
        p.export("compiler", True)
        changed = p.run("trial", "edited", True)
        assert changed != mine
        assert p.run("trial", "edited", False) == changed
        p.restart()
        assert p.run("trial", "edited", False) == changed
        p.export("compiler", False)
        garden("halt")

        # The same change to the support objects alone, with the installed compiler.
        old, new = (MAC / "sdk").read_bytes(), (REORDERED / "sdk").read_bytes()
        s = p.select("frozen", REORDERED)
        now = [(build / name).read_bytes() for name in ("apps/source.bin", "compiler.bin")]
        assert now[1] == parts[1] and old != new and now[0] == parts[0].replace(old, new) and s not in (a, b)
        p.export("support", True)
        support = p.run("trial", "edited", True)
        assert support not in (mine, changed)
        p.restart()
        assert p.run("trial", "edited", False) == support
        p.export("support", False)
        garden("halt")

        # A compiler that works, in an image that names the installed one.
        source.image(build, MAC, "edited")
        shutil.copyfile(BUILD / "build-grants", build / "grants")
        with (build / "initramfs.cpio").open("wb") as out:
            subprocess.run([BUILD / "linux/gen_init_cpio", build / "image.list"], check=True, stdout=out)
        source.sign(build)
        assert "vzrun exited" in garden(*BOOT, ok=False)
        assert b"compiler differs from boot manifest" in console.read_bytes(), console.read_bytes()[-1500:]
        console.with_suffix(".pid").unlink(missing_ok=True)  # Nothing is left to halt.

        # C: a compiler that cannot read what Source sends. An edit made meanwhile stays.
        c = p.select("incompatible")
        assert c not in (a, b, s)
        kept = p.pins(app_edit=support, rollback=original)
        garden("src", "put", "trial", "probe", stdin=probe("later"))
        later = p.code("trial")
        linked = digest(b"garden-link-v1" + c + bytes.fromhex(p.page))
        for _ in range(2):  # A failure is not remembered as a result.
            why = p.jobs(lambda: garden("start", APP, "edit", "runtime=" + p.page, "at=trial", ok=False), linked, 1)
            assert "bad checked input header" in why, why
            assert garden("binaries") == kept
        p.start(support, "edited")
        garden("halt")

        # Back to A. Its builds are still there, and it builds the edit C could not.
        assert p.select("frozen") == a
        assert (p.code("main"), p.code("trial")) == (first, later)
        assert p.run("main", "first", False) == original
        newest = p.run("trial", "later", True)
        p.restart()
        assert p.run("trial", "later", False) == newest

        # Collect what no pin holds. A pin keeps the binary and not the record of
        # its source, so the next build is a job that gives the same bytes again.
        listing = p.pins(app_edit=newest, rollback=original)
        others = {mine, changed, support}
        assert all(binary in listing for binary in others), listing
        garden("collect")
        listing = p.pins(app_edit=newest, rollback=original)
        assert not any(binary in listing for binary in others), listing
        assert p.run("trial", "later", False) == newest
        p.start(original, "first")
        assert p.run("main", "first", True) == original
        garden("src", "put", "trial", "probe", stdin=probe("edited"))
        assert p.code("trial") == edited
        p.export("installed", True)
        assert p.run("trial", "edited", True) == mine
        garden("halt")

        # Without Source or a compiler the pinned original still opens the saved count.
        garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "buildport=0",
               "_build/apps/gateway.g.bin")
        p.start(original, "first")


def main():
    expected = prepare()
    sys.path.insert(0, str(ROOT / "tests"))
    runtime = source.runpy.run_path(str(ROOT / "tests/source-runtime.py"))
    with source.private_build() as build, tempfile.TemporaryDirectory(dir=BUILD) as profile:
        exercise(Path(profile), runtime, build, expected)
    print("replaced the compiler and its support, refused two others, recovered, rebuilt and collected")


if __name__ == "__main__":
    main()
