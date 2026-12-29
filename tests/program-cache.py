"""Programs shared between trees: tools/programs.py and tools/program_cache.py.
Run after gmake native-seed.

First the cache alone: damage, eviction, publishers at once and publishers
that are killed. Then small programs through the compiler VM: a second tree, a
renamed type, sourceof, a changed compiler, bad entries, an edit during the
build and two builds at once. Every shared program is compared with one built
without the cache. --host leaves the VM out.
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
    return sum(entry.stat().st_blocks * 512 for entry in os.scandir(path) if entry.name != "turn")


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


def publisher(path, budget, seed):
    """Put batches in for ever, sometimes stopping for long inside a write."""
    draw, cache, keys = random.Random(seed), Cache(Path(path), int(budget)), names(60)
    write = Path.write_bytes

    def slowly(self, data):
        half = len(data) // 2
        with open(self, "wb", buffering=0) as file:
            file.write(data[:half])
            time.sleep(draw.random() / 200)
            return file.write(data[half:])
    Path.write_bytes = slowly
    while True:
        cache.put({key: image(key) for key in draw.sample(keys, 4)})


def races(tmp):
    """Kill publishers at any moment. A reader sees whole entries or none."""
    path, budget, draw = tmp / "races", 400 * 4096, random.Random(7)
    path.mkdir(mode=0o700)
    cache, keys = Cache(path, budget), names(60)
    start = lambda seed: subprocess.Popen([sys.executable, "-B", __file__, "--publisher", path, str(budget), str(seed)])
    writers = [start(seed) for seed in range(4)]
    hits = misses = parts = 0
    try:
        end, seed = time.monotonic() + 8, 4
        while time.monotonic() < end:
            for key in keys:
                got = cache.get(key)
                assert got is None or got == image(key), key
                hits, misses = hits + bool(got), misses + (not got)
            victim = draw.randrange(4)
            assert writers[victim].poll() is None, "a publisher failed"
            writers[victim].kill()
            writers[victim].wait()
            parts += (path / ".part").exists()
            writers[victim] = start(seed)
            seed += 1
    finally:
        for writer in writers:
            writer.kill()
            writer.wait()
    for entry in os.scandir(path):
        assert entry.name == ".part" or cache.get(entry.name) == image(entry.name), entry.name
    (path / ".part").write_bytes(b"cut short")
    cache.put({keys[0]: image(keys[0])})
    assert not (path / ".part").exists() and 0 < used(path) <= budget
    assert hits > 100 and misses and parts > 10, (hits, misses, parts)
    print(f"{seed} publishers killed, {parts} inside a write, {hits} whole entries read, {misses} misses, {used(path) >> 10} of {budget >> 10} KiB")


HOLDER = '''import subprocess, sys, time
sys.path.insert(0, "tools")
from pathlib import Path
from program_cache import Cache
with Cache(Path(sys.argv[1])).turn() as turn:
    child = subprocess.Popen(["sleep", "60"], pass_fds=turn, stdout=subprocess.DEVNULL)
    print(child.pid, flush=True)
    time.sleep(60)
'''


def turns(tmp):
    """The turn ends with its last holder, however that one ends."""
    path = tmp / "turns"
    path.mkdir(mode=0o700)
    start = lambda: subprocess.Popen([sys.executable, "-B", "-c", HOLDER, path], cwd=ROOT, stdout=subprocess.PIPE, text=True)
    first = start()
    child = int(first.stdout.readline())
    second = start()
    assert "waits for another build" in second.stdout.readline()
    os.set_blocking(second.stdout.fileno(), False)
    first.kill()  # its compiler VM may still run
    first.wait()
    time.sleep(.5)
    assert not second.stdout.readline(), "two builds at once"
    os.kill(child, signal.SIGKILL)
    os.set_blocking(second.stdout.fileno(), True)
    last = int(second.stdout.readline())
    second.kill()
    second.wait()
    os.kill(last, signal.SIGKILL)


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

        def counted(arguments, turn):
            count[0] += len(arguments) - arguments.index("--jobs") - 2
            if during:
                during()
            return compile_batch(arguments, turn)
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
        assert got == status, said.getvalue()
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
    print("a changed target, object, page or compiler: no hit")

    # Damage, and a whole entry that holds another program.
    cache = Cache.open()
    keys = {cache.get(entry.name): entry.name for entry in os.scandir(cache.path) if entry.name != "turn"}
    for bad in ((cache.path / keys[first["plain"]]).read_bytes()[:-9],
                seal(keys[first["plain"]], first["note"]) + first["note"],
                seal(keys[first["plain"]], b"no program") + b"no program"):
        (cache.path / keys[first["plain"]]).write_bytes(bad)
        one.out.exists() and one.forget()
        assert one.build() == 1 and one.read("plain") == first["plain"]
        assert cache.get(keys[first["plain"]]) == first["plain"]
    assert renamed in keys
    print("a damaged entry and two wrong ones: built again and replaced")

    # Source that changes during a build is shared with nobody, even if it is
    # back when the build ends. The next run looks again.
    text = 'fn main = print "%s\\n"\n'
    one.write("plain", text % "first")

    def edit():
        one.write("plain", text % "other")
        one.write("plain", text % "first")
    count = len(os.listdir(cache.path))
    assert one.build("plain", during=edit) == 1 and len(os.listdir(cache.path)) == count
    assert one.build("plain") == 1 and len(os.listdir(cache.path)) == count + 1
    one.write("plain", 'fn main = print 1 + "a"\n')
    assert one.build("plain", status=1) == 0 and len(os.listdir(cache.path)) == count + 1
    print("an edit during a build and a refused program: not shared")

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
