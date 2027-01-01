"""Programs shared between trees: tools/programs.py and tools/program_cache.py.
Run after gmake native-seed.

First the cache alone: damage, eviction, publishers at once and publishers
that are killed. Then small programs through the compiler VM: a second tree, a
renamed type, sourceof, a changed compiler, bad entries, an edit during the
build, a VM that is kept and two builds at once. Every shared program is
compared with one built without the cache. --host leaves the VM out.
"""
from contextlib import redirect_stderr, redirect_stdout
import io
import os
from pathlib import Path
import random
import shutil
import signal
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import program_cache
import programs
from program_cache import Cache, seal

NOTE = '''-- What a session is opened with. %s
fn open_file = exit 0

fn main = print (std.base58.encode (sourceof open_file)) "\\n"
'''
STATE = '''type %s = rec x int, y int
persist state %s
fn main = {
  state.x = state.x + 1
  print "visit " state.x "\\n"
}
'''


def image(key):
    """What the race writes under a key, from 1 to 40 blocks."""
    return key.encode() * (64 + int(key[:2], 16) * 10)


def names(count):
    return [seal(str(i), b"").hex() for i in range(count)]


def used(path):
    return sum(entry.stat().st_blocks * 512 for entry in os.scandir(path) if not entry.name.startswith("turn"))


def entries(tmp):
    cache = Cache(tmp / "entries")
    cache.path.mkdir(mode=0o700)
    key, other = names(2)
    cache.put({key: b"program"})
    path = cache.path / key
    good = path.read_bytes()
    assert cache.get(key) == b"program" and cache.get(other) is None
    for bad in (b"", good[:20], good[:-1], good + b"x", good[:32] + b"Program", b"x" + good[1:], bytes(5 << 20)):
        path.write_bytes(bad)
        assert cache.get(key) is None, bad[:40]
    path.write_bytes(good)
    shutil.copyfile(path, cache.path / other)
    assert cache.get(other) is None  # an entry is good for its own key alone
    (cache.path / other).unlink()
    (cache.path / other).symlink_to(path)
    assert cache.get(other) is None
    cache.put({other: b"other"})
    assert cache.get(other) == b"other" and cache.get(key) == b"program"

    # The least recently used make room, before anything is written.
    keys = names(20)
    small = Cache(tmp / "small", 10 * 4096)
    small.path.mkdir(mode=0o700)
    for i, name in enumerate(keys[:10]):
        small.put({name: b"p"})
        os.utime(small.path / name, (i, i))
    assert small.get(keys[0]) == b"p"
    small.put({keys[10]: b"p", keys[11]: b"p" * 5000, keys[12]: bytes(4 << 20)})
    held = [i for i, name in enumerate(keys) if small.get(name)]
    assert held == [0, 4, 5, 6, 7, 8, 9, 10, 11], held
    assert used(small.path) == small.budget
    # One that is replaced takes no more room, so all four fit.
    four = Cache(tmp / "four", 4 * 4096)
    four.path.mkdir(mode=0o700)
    for i, name in enumerate(keys[:3]):
        four.put({name: b"p"})
        os.utime(four.path / name, (i, i))
    four.put({keys[0]: b"q", keys[3]: b"p"})
    assert [four.get(name) for name in keys[:4]] == [b"q", b"p", b"p", b"p"]

    # A place that others can open, or that is not there to be made, is none.
    for name, mode in (("open", 0o755), ("none", None)):
        path = tmp / name
        path.mkdir(mode=mode) if mode else path.write_text("a file")
        os.environ["GARDEN_PROGRAM_CACHE"] = str(path)
        said = io.StringIO()
        with redirect_stderr(said):
            assert Cache.open().path is None
        assert "without the shared programs" in said.getvalue()
    os.environ["GARDEN_PROGRAM_CACHE"] = ""
    assert Cache.open().path is None
    os.environ["GARDEN_PROGRAM_CACHE"] = str(tmp / "a/new/one")
    assert Cache.open().path.stat().st_mode & 0o777 == 0o700


def publisher(path, budget, seed, pause):
    """Put batches in for ever. Stop for a moment inside each write, and say
    so the first time."""
    draw, cache, keys, said = random.Random(seed), Cache(Path(path), int(budget)), names(60), []

    def slowly(self, data):
        half = len(data) // 2
        with open(self, "wb", buffering=0) as file:
            file.write(data[:half])
            said or print("writing", flush=True)
            said.append(True)
            time.sleep(draw.random() * float(pause))
            return file.write(data[half:])
    Path.write_bytes = slowly
    while True:
        cache.put({key: image(key) for key in draw.sample(keys, 4)})


def races(tmp):
    """Kill publishers at any moment. A reader sees whole entries or none."""
    path, budget, draw = tmp / "races", 400 * 4096, random.Random(7)
    path.mkdir(mode=0o700)
    cache, keys = Cache(path, budget), names(60)

    def start(seed, pause=.005):
        return subprocess.Popen([sys.executable, "-B", __file__, "--publisher", path, str(budget), str(seed), str(pause)],
                                stdout=subprocess.PIPE, text=True)

    def stop(writer):
        writer.kill()
        assert writer.wait() == -signal.SIGKILL, "a publisher failed"
        writer.stdout.close()

    # One that is killed in the middle of its write.
    writer = start(0, pause=600)
    assert writer.stdout.readline() == "writing\n"
    stop(writer)
    assert os.listdir(path) == [".part"] and not any(map(cache.get, keys))
    cache.put({keys[0]: image(keys[0])})
    assert os.listdir(path) == [keys[0]] and cache.get(keys[0]) == image(keys[0])

    writers = [start(seed) for seed in range(4)]
    hits = misses = killed = 0
    end = time.monotonic() + 120
    try:
        while killed < 40 or hits < 1000 or not misses:
            assert time.monotonic() < end, (killed, hits, misses)
            victim = draw.randrange(4)
            assert writers[victim].stdout.readline() == "writing\n", "a publisher failed"
            for key in keys:
                got = cache.get(key)
                assert got is None or got == image(key), key
                hits, misses = hits + bool(got), misses + (not got)
            stop(writers[victim])
            killed += 1
            writers[victim] = start(4 + killed)
        for writer in writers:
            stop(writer)
    finally:
        for writer in writers:
            writer.kill()
    for entry in os.scandir(path):
        assert entry.name == ".part" or cache.get(entry.name) == image(entry.name), entry.name
    cache.put({keys[0]: image(keys[0])})
    assert not (path / ".part").exists() and 0 < used(path) <= budget
    print(f"{killed} publishers killed, {hits} whole entries read, {misses} misses, {used(path) >> 10} of {budget >> 10} KiB")


HOLDER = '''import sys, time
sys.path.insert(0, "tools")
from pathlib import Path
from program_cache import Cache
with Cache(Path(sys.argv[1])).turn(sys.argv[2:]):
    print("holds", flush=True)
    time.sleep(60)
'''


def turns(tmp):
    """The turn ends with its holder, however that ends."""
    path = tmp / "turns"
    path.mkdir(mode=0o700)
    # Keys of one parity share a turn. The smallest counts.
    start = lambda *keys: subprocess.Popen([sys.executable, "-B", "-c", HOLDER, path, *keys], cwd=ROOT, stdout=subprocess.PIPE, text=True)

    def stop(holder):
        holder.kill()
        holder.wait()
        holder.stdout.close()
    first = start("b", "3")
    assert first.stdout.readline() == "holds\n"
    second = start("5", "c")
    assert "waits for another build" in second.stdout.readline()
    # A build of one program waits for nobody, nor do two of other programs.
    one, other = start("3"), start("d", "2")
    assert one.stdout.readline() == other.stdout.readline() == "holds\n"
    stop(one)
    stop(other)
    os.set_blocking(second.stdout.fileno(), False)
    time.sleep(.5)
    assert not second.stdout.readline(), "two builds at once"
    os.set_blocking(second.stdout.fileno(), True)
    stop(first)
    assert second.stdout.readline() == "holds\n"
    stop(second)

    # Without a lock a build goes on, and its own error is its own.
    said = io.StringIO()
    with redirect_stderr(said), Cache(tmp / "deleted").turn(["2", "4"]):
        pass
    assert "without the shared programs" in said.getvalue()
    try:
        with Cache(path).turn(["2", "4"]):
            raise OSError("mine")
    except OSError as error:
        assert str(error) == "mine"


class Tree:
    """A copy of the library with three programs, and its output."""
    def __init__(self, path):
        self.path, self.src, self.out = path, path / "src", path / "build"
        shutil.copytree(ROOT / "src/std", self.src / "std")
        for name in ("prelude.g", "std.g"):
            shutil.copyfile(ROOT / "src" / name, self.src / name)
        self.write("plain", 'fn main = print "plain\\n"\n')
        self.write("note", NOTE % "One.")
        self.write("state", STATE % ("Point", "Point"))

    def write(self, name, text):
        (self.src / (name + ".g")).write_text(text)

    def build(self, *names, inputs="_build/native", cache=True, status=0, during=None):
        """Build here. Return how many programs a VM compiled."""
        count, compile_batch, here = [0], programs.compile_batch, os.environ["GARDEN_PROGRAM_CACHE"]

        def counted(arguments):
            count[0] += len(arguments) - arguments.index("--jobs") - 2
            if during:
                during()
            return compile_batch(arguments)
        arguments = ["programs.py", "--build", self.out, "--inputs", inputs, "--tree", self.src,
                     *(f"{name}.main={name}.bin" for name in names or ("plain", "note", "state"))]
        argv, sys.argv, programs.compile_batch = sys.argv, [str(a) for a in arguments], counted
        if not cache:
            os.environ["GARDEN_PROGRAM_CACHE"] = ""
        said = io.StringIO()
        try:
            with redirect_stdout(said), redirect_stderr(said):
                got = programs.main()
        finally:
            sys.argv, programs.compile_batch, os.environ["GARDEN_PROGRAM_CACHE"] = argv, compile_batch, here
        self.said = said.getvalue()
        assert got == status, self.said
        return count[0]

    def read(self, name):
        return (self.out / (name + ".bin")).read_bytes()

    def forget(self):
        shutil.rmtree(self.out)


def shared(tmp):
    os.environ["GARDEN_PROGRAM_CACHE"] = str(tmp / "shared")
    one, two = Tree(tmp / "one"), Tree(tmp / "elsewhere/two")
    three = ("plain", "note", "state")
    assert one.build() == 3 and one.build() == 0
    first = {name: one.read(name) for name in three}
    assert two.build() == 0 and {name: two.read(name) for name in three} == first
    # Without the cache nothing taken from it passes for this tree's own.
    assert two.build(cache=False) == 3 and {name: two.read(name) for name in three} == first
    assert two.build(cache=False) == 0
    print("a second tree: 3 of 3 shared, the bytes it builds itself")

    # The code hash is the same. The names a store holds are not.
    code = lambda tree: subprocess.check_output([programs.LANG, "hash", tree.src, "state.main"], text=True).split()[1]
    before = code(two)
    two.write("state", STATE % ("Place", "Place"))
    assert code(two) == before and two.build() == 1 and two.read("state") != first["state"]
    renamed = two.read("state")
    # A comment that sourceof reaches changes the program that asks for it.
    two.write("note", NOTE % "Two.")
    assert two.build() == 1 and two.read("note") != first["note"] and two.read("plain") == first["plain"]
    # An edit that no program reaches rebuilds none. Going back finds the old.
    two.write("other", "fn unused = 1\n")
    assert two.build() == 0
    two.write("note", NOTE % "One.")
    two.write("state", STATE % ("Point", "Point"))
    assert two.build() == 0 and {name: two.read(name) for name in three} == first
    print("a renamed type, sourceof and an unrelated edit: 1, 1 and 0 built")

    # Every input of the compiler is in the key.
    inputs = tmp / "inputs"
    shutil.copytree(ROOT / "_build/native", inputs, ignore=lambda d, _: [n for n in os.listdir(d) if n not in
                    ("guest", "linker", "sdk", "runtime.bin", "target.bin")])
    tools = programs.toolchain(inputs)
    assert tools == programs.toolchain(ROOT / "_build/native")
    driver = tmp / "checkout/tools/native-build.py"
    driver.parent.mkdir(parents=True)
    root, programs.ROOT = programs.ROOT, tmp / "checkout"
    for suffix in ("", "#"):
        driver.write_text((ROOT / "tools/native-build.py").read_text() + suffix)
        assert (programs.toolchain(inputs) == tools) == (not suffix)
    programs.ROOT = root
    for name in ("target.bin", "guest/sdk", "linker/runtime.bin"):
        path, data = inputs / name, (inputs / name).read_bytes()
        path.write_bytes(data[:-1] + bytes([data[-1] ^ 1]))
        assert programs.toolchain(inputs) != tools, name
        path.write_bytes(data)
    seed, programs.SEED = programs.SEED, tmp / "seed"
    compiler, programs.COMPILER = programs.COMPILER, tmp / "seed/batch.bin"
    programs.SEED.mkdir()
    (programs.SEED / "seed.ok").touch()
    for suffix in (b"", b"x"):
        programs.COMPILER.write_bytes(compiler.read_bytes() + suffix)
        shutil.copyfile(programs.COMPILER, programs.SEED / "image.cpio")
        assert (programs.toolchain(inputs) == tools) == (not suffix)
    programs.SEED, programs.COMPILER = seed, compiler
    # The web's target through the driver itself: no hit on the Mac's programs.
    web = ROOT / "_build/web/native"
    if (web / "guest/sdk").exists():
        one.forget()
        assert one.build("plain", inputs=web) == 1 and one.read("plain") != first["plain"]
        assert one.build("plain") == 0 and one.read("plain") == first["plain"]
    else:
        print("no web build here: its programs were not tried")
    print("a changed target, object, page or compiler: no hit")

    # Damage, and a whole entry that holds another program.
    cache = Cache.open()
    keys = {cache.get(entry.name): entry.name for entry in os.scandir(cache.path) if not entry.name.startswith("turn")}
    for bad in ((cache.path / keys[first["plain"]]).read_bytes()[:-9],
                seal(keys[first["plain"]], first["note"]) + first["note"],
                seal(keys[first["plain"]], b"no program") + b"no program"):
        (cache.path / keys[first["plain"]]).write_bytes(bad)
        one.out.exists() and one.forget()
        assert one.build() == 1 and one.read("plain") == first["plain"]
        assert cache.get(keys[first["plain"]]) == first["plain"]
    assert renamed in keys
    print("a damaged entry and two wrong ones: built again and replaced")

    # A build is of the text that it began with. Neither an edit nor a
    # directory that is swapped and put back gets into its program or its key.
    text = 'fn main = print "%s\\n"\n'
    one.write("plain", text % "first")
    count = len(os.listdir(cache.path))
    assert one.build("plain", during=lambda: one.write("plain", text % "other")) == 1 and b"first" in one.read("plain")
    assert one.build("plain") == 1 and b"other" in one.read("plain")
    one.write("plain", text % "first")
    assert one.build("plain") == 0 and len(os.listdir(cache.path)) == count + 2
    freeze = programs.freeze

    def late(*args):
        """An edit right after the copy, before anything reads it."""
        copy = freeze(*args)
        one.write("plain", text % "late")
        return copy
    one.write("plain", text % "early")
    programs.freeze = late
    assert one.build("plain") == 1 and b"early" in one.read("plain")
    programs.freeze = freeze
    assert one.build("plain") == 1 and b"late" in one.read("plain")
    for tree in (one, two):
        (tree.src / "inner").mkdir()
        tree.write("inner/state", STATE % ("Here", "Here"))

    def swap():
        (one.src / "inner").rename(tmp / "aside")
        (one.src / "inner").mkdir()
        one.write("inner/state", STATE % ("Away", "Away"))
    assert one.build("inner.state", during=swap) == 1
    shutil.rmtree(one.src / "inner")
    (tmp / "aside").rename(one.src / "inner")
    assert one.build("inner.state") == 0 and two.build("inner.state") == 0
    assert two.build("inner.state", cache=False) == 1 and one.read("inner.state") == two.read("inner.state")
    count = len(os.listdir(cache.path))

    # What a changed driver built is shared with nobody.
    one.write("plain", text % "tools")
    (tmp / "checkout/_build").symlink_to(ROOT / "_build")
    programs.ROOT = tmp / "checkout"
    assert one.build("plain", during=lambda: driver.write_text(driver.read_text() + "#")) == 1
    programs.ROOT = root
    assert len(os.listdir(cache.path)) == count
    one.write("plain", 'fn main = print 1 + "a"\n')
    assert one.build("plain", status=1) == 0 and len(os.listdir(cache.path)) == count
    print("an edit and a swapped directory during a build: the text it began with. A changed driver, a refused program: not shared")

    # A file that is not text is no receipt.
    one.write("plain", text % "receipt")
    assert one.build("plain") == 1
    (one.out / "obj/plain.native").write_bytes(b"\xff\xfe")
    assert one.build("plain") == 0 and one.build("plain") == 0

    # A linked file or directory is source as well. One that leads nowhere is
    # an error.
    (tmp / "one/linked").mkdir()
    one.write("../linked/far", 'const WORD str = "linked"\n')
    (one.src / "near").symlink_to("../linked")
    (one.src / "word.g").symlink_to("../linked/far.g")
    one.write("plain", 'fn main = print near.far.WORD word.WORD "\\n"\n')
    assert one.build("plain") == 1 and b"linked" in one.read("plain")
    (tmp / "one/linked/far.g").rename(tmp / "one/linked/gone.g")
    assert one.build("plain", status=2) == 0
    (one.src / "near").unlink()
    (one.src / "word.g").unlink()

    # A root that does not exist, or that uses one, costs the others nothing.
    one.write("bad", "fn main = {\n  use std.nosuch\n  nosuch.run ()\n}\n")
    one.write("plain", text % "bad")
    assert one.build("bad", "plain", "bad", status=1) == 1 and one.build("bad", "plain", status=1) == 0
    one.write("plain", text % "beside")
    assert one.build("plain", "gone", status=1) == 1 and b"beside" in one.read("plain")
    assert one.build("plain", "gone", status=1) == 0 and one.build("plain") == 0

    # What lang says of a refused program is said once, whether two programs
    # reach it or the whole tree does not read.
    one.write("shared", "const WORD str = 5\n")
    for name in ("bad", "worse"):
        one.write(name, 'fn main = print shared.WORD "\\n"\n')
    one.write("plain", text % "told")
    assert one.build("bad", "worse", "plain", "gone", "no/name", status=1) == 1 and b"told" in one.read("plain")
    assert one.said.count("E008 shared.WORD") == 1 and one.said.count("no definition named gone.main") == 1, one.said
    one.write("shared", "const WORD str = (\n")
    assert one.build("bad", "worse", "plain", status=1) == 0 and b"told" in one.read("plain")
    assert one.said.count("E001 shared.WORD") == 1 and "3 of 3 programs were not built" in one.said, one.said
    one.write("shared", 'const WORD str = "x"\n')

    # A cache that cannot be written, or that goes away, fails no build. Nor
    # does the record of a kept VM, which would be there.
    for keep in ("0", "1"):
        os.environ["GARDEN_KEEP_COMPILER"] = keep
        Cache.open()
        one.forget()
        os.chmod(cache.path, 0o500)
        one.write("plain", text % f"closed {keep}")
        one.write("note", NOTE % f"Closed {keep}.")
        assert one.build("plain", "note") == 2 and one.build("plain", "note") == 0
        os.chmod(cache.path, 0o700)
        one.write("plain", text % f"deleted {keep}")
        one.write("note", NOTE % f"Deleted {keep}.")
        assert one.build("plain", "note", during=lambda: shutil.rmtree(cache.path)) == 2 and one.build("plain", "note") == 0
        assert not (cache.path / "vm").exists()
    print("a refused program, an unreadable tree and a lost cache: the rest is built, an error is said once")

    # A VM that is kept gives the same programs, to another tree as well.
    os.environ["GARDEN_KEEP_COMPILER"] = "0"
    one.write("plain", text % "not kept")
    assert one.build("plain") == 1 and not (cache.path / "vm").exists()
    os.environ["GARDEN_KEEP_COMPILER"] = "1"
    vms = set()
    for tree, word in ((one, "kept"), (two, "again"), (one, "once more")):
        tree.write("plain", text % word)
        tree.write("note", NOTE % word)
        assert tree.build("plain", "note") == 2 and word.encode() in tree.read("plain")
        vms.add((cache.path / "vm").read_text())
    assert len(vms) == 1, vms
    got = one.read("plain"), one.read("note")
    one.forget()
    assert one.build("plain", "note", cache=False) == 2 and (one.read("plain"), one.read("note")) == got
    del os.environ["GARDEN_KEEP_COMPILER"]
    programs.compile_batch(["--tree", one.src, "--out", tmp / "ends", "--keep", cache.path / "vm", "--jobs", programs.jobs(), "gone.main"])
    print("a kept VM: three batches of two trees, the same bytes")

    # Two trees at once with nothing in the cache: one VM.
    shutil.rmtree(cache.path)
    trees = [Tree(tmp / name) for name in ("left", "right")]
    runs = [subprocess.Popen([sys.executable, "-B", "tools/programs.py", "--build", tree.out, "--inputs", "_build/native", "--tree",
                              tree.src, *(f"{name}.main={name}.bin" for name in three)],
                             cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True) for tree in trees]
    said = [run.communicate()[0] for run in runs]
    assert [run.returncode for run in runs] == [0, 0], said
    assert sorted("waits" in text for text in said) == [False, True], said
    assert sum("native 3 programs of" in text for text in said) == 1, said
    assert all(tree.read(name) == first[name] for tree in trees for name in three)
    print("two builds at once: one VM, the second takes its programs")


def main():
    if sys.argv[1:2] == ["--publisher"]:
        return publisher(*sys.argv[2:])
    os.chdir(ROOT)
    os.environ.pop("GARDEN_KEEP_COMPILER", None)
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory).resolve()
        entries(tmp)
        races(tmp)
        turns(tmp)
        if sys.argv[1:] != ["--host"]:
            shared(tmp)
    print("program cache passed")


if __name__ == "__main__":
    main()
