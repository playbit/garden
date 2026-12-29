"""Build G programs natively and publish the ones that are out of date.

python3 tools/programs.py --build _build --tree src ROOT=PATH...

PATH is the binary under --build, such as tests/hello.g.bin. lang checks every
root, and a root whose source and compiler are those of the binary already
there is left alone, so an unchanged file keeps its time. What another tree of
this person built from the same source and compiler is taken from
tools/program_cache.py. The others go to tools/native-build.py in one batch, a
batch at a time on this Mac. A result is published, with its .g.deps, only if
it is the program lang checked. Exit 1 if any root was refused, with its
diagnostic. The files it had stay, out of date. Exit 2 if the VM failed.
Nothing falls back to C.

A binary is a development build's, wherever it came from. Its receipt gives no
installed Garden a reason to run it. Set GARDEN_PROGRAM_CACHE to nothing to
build from this tree alone.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from fcntl import LOCK_EX, flock
from hashlib import sha256
from importlib import machinery, util
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import traceback

from program_cache import Cache

ROOT = Path(__file__).resolve().parents[1]
LANG = ROOT / "_build/lang"
SEED = ROOT / "_build/native/seed"
COMPILER = SEED / "batch.bin"
COMPILED = SEED / "batch.ok"  # touched when batch.bin was found the same too
TRAILER = 140  # struct sys_program, cell/sys.h
ONE_WRITER = 1  # SYS_BINARY_ONE_WRITER
BUILT, SHARED = "built", "shared"  # what a receipt says of its binary


class Failure(Exception):
    """Nothing can be said of any program."""


def jobs():
    """Cells at once, with twice what the VM gives each to spare for the Mac."""
    ram = os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES")
    return max(1, min(8, os.cpu_count(), ram >> 32))


def toolchain(inputs):
    """Everything besides its source that decides a program's bytes. The
    driver writes the request's header."""
    if not (SEED / "seed.ok").exists():
        raise Failure("no compiler image: run gmake native-seed")
    # The VM boots the image. A make that ended before it leaves one with the
    # compiler of before, and what that builds must not pass for this one's.
    if COMPILER.read_bytes() not in (SEED / "image.cpio").read_bytes():
        raise Failure("the compiler image is older than its compiler: run gmake native-seed")
    files = (ROOT / "tools/native-build.py", COMPILER, inputs / "target.bin", inputs / "guest/sdk", inputs / "linker/runtime.bin")
    return b"".join(sha256(path.read_bytes()).digest() for path in files)


def stamp(tree):
    """Changes if anything in the tree does, even to its old bytes and back."""
    rows = []
    for parent, dirs, files in os.walk(tree, followlinks=True):
        dirs.sort()
        for path in (parent, *(os.path.join(parent, name) for name in sorted(files))):
            try:
                about = os.stat(path)
            except FileNotFoundError:
                continue  # an editor's link or temporary file
            rows.append((path, about.st_ino, about.st_size, about.st_ctime_ns))
    return rows


def sources(tree, roots):
    """The hash of all the source each root reaches, names and comments
    included. The code hash of lang check leaves out names that a binary
    holds. None if lang cannot say, which its check then explains."""
    run = subprocess.run([LANG, "sources", tree, *roots], capture_output=True, text=True)
    rows = run.stdout.split() if run.returncode == 0 else ["-"] * len(roots)
    return [None if row == "-" else row for row in rows]


class Program:
    def __init__(self, build, root, path):
        self.root = root
        self.binary = build / path
        self.deps = self.binary.with_suffix(".deps")
        self.record = (build / "obj" / path).with_suffix(".native")

    def check(self, tree, directory):
        """What lang says of the program, or None and its diagnostic."""
        out = directory / (self.root + ".deps")
        run = subprocess.run([LANG, "check", tree, self.root, out], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        self.want = out.read_bytes() if run.returncode == 0 else None
        return run.stderr or f"{self.root}: lang ended with status {run.returncode}"

    def current(self, checker, origins):
        """Whether this lang passed this source and the pair is what it gave."""
        try:
            receipt = self.key and self.record.read_text()
            return receipt and receipt in [self.receipt(checker, origin, self.binary.read_bytes(), self.deps.read_bytes()) for origin in origins]
        except OSError:
            return False

    def receipt(self, checker, origin, image, deps):
        return " ".join((self.key, checker, origin, sha256(image).hexdigest(), sha256(deps).hexdigest())) + "\n"

    def admit(self, image):
        """Why the compiled program is not the one lang checked, or None."""
        code, boot, writer = self.want.decode().splitlines()[0].split()
        trailer = image[-TRAILER:]
        if len(image) <= TRAILER or trailer[:8] != b"GRNPRG4\0":
            return "no program trailer"
        if (trailer[8:40].hex(), trailer[40:72].hex()) != (code, boot):
            return "its source changed during the build, or the two checkers disagree: build again"
        if int.from_bytes(image[4:8], "little") & ONE_WRITER != int(writer):
            return "it asks for another right to its store than lang found"
        return None

    def publish(self, image, checker, origin):
        """Replace the pair under a lock, since two builds may finish at once.
        Without a checker its source is not known, and the next run looks at
        it again."""
        for path in (self.binary, self.record):
            path.parent.mkdir(parents=True, exist_ok=True)
        lock = os.open(self.binary.parent, os.O_RDONLY)
        try:
            flock(lock, LOCK_EX)
            receipt = self.receipt(checker, origin, image, self.want) if checker and self.key else ""
            for path, data in ((self.deps, self.want), (self.binary, image), (self.record, receipt.encode())):
                if path.is_file() and path.read_bytes() == data:
                    continue
                part = path.with_name(f".{path.name}.{os.getpid()}")
                part.write_bytes(data)
                part.replace(path)
        finally:
            os.close(lock)


def compile_batch(arguments):
    """The status of tools/native-build.py, run in this process: its VM ends
    with the process that started it, also when a caller kills that one."""
    loader = machinery.SourceFileLoader("native_build", str(ROOT / "tools/native-build.py"))
    driver = util.module_from_spec(util.spec_from_loader(loader.name, loader))
    loader.exec_module(driver)
    return driver.main([str(a) for a in arguments])


def share(programs, cache, checker):
    """Publish what another build left in the cache. Return the others."""
    missing = []
    for program in programs:
        image = program.key and cache.get(program.key)
        if image and program.admit(image) is None:
            program.publish(image, checker, SHARED)
        else:
            missing.append(program)
    if len(missing) < len(programs):
        print(f"native {len(programs) - len(missing)} of {len(programs)} programs from another build", flush=True)
    return missing


def build(programs, args, directory, cache, checker, steady):
    """Compile the programs in one VM. Return how many were not built."""
    print(f"native {programs[0].root}" if len(programs) == 1 else f"native {len(programs)} programs of {args.tree}", flush=True)
    status = compile_batch(["--tree", args.tree, "--inputs", args.inputs, "--out", directory,
                            "--jobs", str(min(jobs(), len(programs))), *(p.root for p in programs)])
    if not steady():
        checker = None
    images, failed = {}, len(programs)
    for program in programs:
        result = directory / (program.root + ".bin")
        if not result.exists():
            continue
        image = result.read_bytes()
        why = program.admit(image)
        if why:
            print(f"{program.root}: {why}", file=sys.stderr)
            continue
        # The compiler hashes what it is given. Were the source prepared from
        # another reading of the tree than lang's, the key would be wrong.
        known = checker and program.source == (directory / (program.root + ".source")).read_text()
        if checker and program.key and not known:
            print(f"{program.root}: lang and the source freezer disagree about its source: run gmake", file=sys.stderr)
        program.publish(image, known and checker, BUILT)
        if known:
            images[program.key] = image
        failed -= 1
    cache.put(images)
    if status not in (0, 1):
        raise Failure("the build ended early")
    return failed


def run():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--build", type=Path, default=Path("_build"))
    parser.add_argument("--tree", type=Path, default=Path("src"))
    parser.add_argument("--inputs", type=Path, help="target inputs, BUILD/native if not given")
    parser.add_argument("program", nargs="+", metavar="ROOT=PATH")
    args = parser.parse_args()
    if not all("=" in text for text in args.program):
        parser.error("each program is ROOT=PATH")
    args.build.mkdir(parents=True, exist_ok=True)
    args.inputs = args.inputs or args.build / "native"
    programs = [Program(args.build, *text.split("=", 1)) for text in args.program]
    before, tools = stamp(args.tree), toolchain(args.inputs)

    def steady():
        """Whether what is built now is of the source and compiler in the keys."""
        return stamp(args.tree) == before and toolchain(args.inputs) == tools

    for program, source in zip(programs, sources(args.tree, [p.root for p in programs])):
        program.source = source
        program.key = source and sha256(tools + bytes.fromhex(source)).hexdigest()
    cache = Cache.open()
    origins = (BUILT, SHARED) if cache.path else (BUILT,)
    checker = sha256(LANG.read_bytes()).hexdigest()
    with tempfile.TemporaryDirectory(dir=args.build, prefix="programs.") as tmp:
        directory = Path(tmp)
        with ThreadPoolExecutor(os.cpu_count()) as pool:
            stale = [p for p, ok in zip(programs, pool.map(lambda p: p.current(checker, origins), programs)) if not ok]
            reports = list(pool.map(lambda p: p.check(args.tree, directory), stale))
        # An error in a file that many programs reach is one error.
        for report in dict.fromkeys(r for p, r in zip(stale, reports) if p.want is None):
            print(report.rstrip(), file=sys.stderr)
        checked = [p for p in stale if p.want is not None]
        failed = len(stale) - len(checked)
        missing = share(checked, cache, checker if steady() else None) if checked else []
        if missing:
            with cache.turn(len(missing)):
                # The build before this one may have been of the same source.
                missing = share(missing, cache, checker if steady() else None)
                failed += build(missing, args, directory, cache, checker, steady) if missing else 0
    if failed:
        newer = [p for p in (ROOT / "src/sys/compiler").rglob("*.g") if p.stat().st_mtime > COMPILED.stat().st_mtime]
        if newer:
            print("The native compiler is older than src/sys/compiler: run gmake native-seed", file=sys.stderr)
        print(f"{failed} of {len(programs)} programs were not built", file=sys.stderr)
    return 1 if failed else 0


def main():
    try:
        return run()
    except (Failure, OSError) as error:
        print(f"programs: {error}", file=sys.stderr)
        return 2
    except Exception:  # a defect here must not read as status 1, a refused program
        traceback.print_exc()
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
