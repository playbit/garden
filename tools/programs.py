"""Build G programs natively and publish the ones that are out of date.

python3 tools/programs.py --build _build --tree src ROOT=PATH...

PATH is the binary under --build, such as tests/hello.g.bin. The source is
copied first, and all below is of the copy. lang checks every root, and a root
whose source and compiler are those of the binary already there is left alone,
so an unchanged file keeps its time. What another tree of this person built
from the same source and compiler is taken from tools/program_cache.py. The
others go to tools/native-build.py in one batch, two batches at a time. A
result is published, with its .g.deps, only if it is the program lang checked.
Exit 1 if any root was refused, with its diagnostic. The files it had stay,
out of date. Exit 2 if the VM failed or the source cannot be read. Nothing
falls back to C. --children also builds what the roots can start, and reads
"ROOT PATH" for every program of the tree from standard input.

A binary is a development build's, wherever it came from. Its receipt gives no
installed Garden a reason to run it. Set GARDEN_PROGRAM_CACHE to nothing to
build from this tree alone.

Set GARDEN_KEEP_COMPILER to 1 to leave the VM up for the next build, which then
starts sooner. There is one for each person, and it ends after ten minutes
without a build. Its record is in the directory of the shared programs.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from fcntl import LOCK_EX, flock
from hashlib import sha256
from importlib import machinery, util
import os
from pathlib import Path
import shutil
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
    driver reads the tree and writes the request's header, and the compiler's
    /batch prepares the source."""
    if not (SEED / "seed.ok").exists():
        raise Failure("no compiler image: run gmake native-seed")
    # The VM boots the image. A make that ended before it leaves one with the
    # compiler of before, and what that builds must not pass for this one's.
    if COMPILER.read_bytes() not in (SEED / "image.cpio").read_bytes():
        raise Failure("the compiler image is older than its compiler: run gmake native-seed")
    files = (ROOT / "tools/native-build.py", COMPILER, inputs / "target.bin", inputs / "guest/sdk", inputs / "linker/runtime.bin")
    return b"".join(sha256(path.read_bytes()).digest() for path in files)


def freeze(tree, copy):
    """Copy the G files. The key, the check and the program are then of one
    text, whatever becomes of the tree during the build."""
    def others(parent, names):
        return [name for name in names if name[0] == "." or not (name.endswith(".g") or os.path.isdir(os.path.join(parent, name)))]
    try:
        shutil.copytree(tree, copy, ignore=others, copy_function=shutil.copyfile)
    except shutil.Error as error:
        raise Failure("the source cannot be read\n" + "\n".join(f"{name}: {why}" for name, _, why in error.args[0])) from None
    return copy


def sources(tree, roots):
    """The hash of all the source each root reaches, names and comments
    included. The code hash of lang check leaves out names that a binary
    holds. None if lang cannot say, which its check then explains."""
    run = subprocess.run([LANG, "sources", tree, *roots], capture_output=True, text=True)
    rows = run.stdout.split() if run.returncode == 0 else ["-"] * len(roots)
    return [None if row == "-" else row for row in rows]


def check(programs, tree, directory):
    """Set what lang says of each program, None for one it refused, and return
    the diagnostics of those."""
    if not programs:
        return []
    run = subprocess.run([LANG, "check", tree, f"{directory}/", *(p.root for p in programs)], capture_output=True, text=True)
    rows = run.stdout.split()
    if len(rows) != len(programs):  # the tree itself is refused, or lang failed
        for program in programs:
            program.want = None
        return [run.stderr or f"lang ended with status {run.returncode}"]
    reports = []
    for program, status in zip(programs, rows):
        program.want = (directory / (program.root + ".deps")).read_bytes() if status == "0" else None
        if program.want is None:
            said = directory / (program.root + ".err")  # not there for a root that names no file
            reports.append((said.read_text() if said.is_file() else run.stderr) or f"{program.root}: lang ended with status {status}")
    return reports


class Program:
    def __init__(self, build, root, path):
        self.root = root
        self.binary = build / path
        self.deps = self.binary.with_suffix(".deps")
        self.record = (build / "obj" / path).with_suffix(".native")
        self.want = None  # its requirements, once lang has passed them

    def current(self, checker, origins):
        """Whether this lang passed this source and the pair is what it gave."""
        try:
            receipt = self.key and self.record.read_text()
            image, deps = self.binary.read_bytes(), self.deps.read_bytes()
        except (OSError, ValueError):
            return False
        if not receipt or receipt not in [self.receipt(checker, origin, image, deps) for origin in origins]:
            return False
        self.want = deps
        return True

    def children(self):
        """The programs it can start, by name."""
        rows = map(str.split, self.want.decode().splitlines()[1:]) if self.want is not None else ()
        return [name for kind, _, name in rows if kind == "prog"]

    def receipt(self, checker, origin, image, deps):
        return " ".join((self.key, checker, origin, sha256(image).hexdigest(), sha256(deps).hexdigest())) + "\n"

    def admit(self, image):
        """Why the compiled program is not the one lang checked, or None. A
        table of named stores is not compared, since lang does not give it."""
        code, boot, writer = self.want.decode().splitlines()[0].split()
        trailer = image[-TRAILER:]
        if len(image) <= TRAILER or trailer[:8] != b"GRNPRG4\0":
            return "no program trailer"
        if (trailer[8:40].hex(), trailer[40:72].hex()) != (code, boot):
            return "the two checkers disagree: run gmake"
        if int.from_bytes(image[4:8], "little") & ONE_WRITER != int(writer):
            return "it asks for another right to its store than lang found"
        return None

    def publish(self, image, checker, origin):
        """Replace the pair under a lock, since two builds may finish at once.
        Without a checker its compiler is not known, and the next run looks at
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


def build(programs, args, tree, directory, cache, checker, steady):
    """Compile the programs in one VM. Return how many were not built."""
    print(f"native {programs[0].root}" if len(programs) == 1 else f"native {len(programs)} programs of {args.tree}", flush=True)
    keep = os.environ.get("GARDEN_KEEP_COMPILER") == "1" and cache.path
    vm = ["--keep", cache.path / "vm", "--jobs", jobs()] if keep else ["--jobs", min(jobs(), len(programs))]
    status = compile_batch(["--tree", tree, "--inputs", args.inputs, "--out", directory, *vm, *(p.root for p in programs)])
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
        program.publish(image, checker, BUILT)
        if checker and program.key:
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
    parser.add_argument("--children", action="store_true", help="also build what the programs can start")
    parser.add_argument("program", nargs="+", metavar="ROOT=PATH")
    args = parser.parse_args()
    if not all("=" in text for text in args.program):
        parser.error("each program is ROOT=PATH")
    args.build.mkdir(parents=True, exist_ok=True)
    args.inputs = args.inputs or args.build / "native"
    new = [Program(args.build, *text.split("=", 1)) for text in args.program]
    paths = dict(line.split() for line in sys.stdin) if args.children else {}
    tools = toolchain(args.inputs)

    def steady():
        """Whether what is built now is of the compiler in the keys."""
        return toolchain(args.inputs) == tools

    cache = Cache.open()
    origins = (BUILT, SHARED) if cache.path else (BUILT,)
    checker = sha256(LANG.read_bytes()).hexdigest()
    with tempfile.TemporaryDirectory(dir=args.build, prefix="programs.") as tmp:
        directory = Path(tmp)
        tree = freeze(args.tree, directory / "source")
        programs, stale, reports = [], [], []
        while new:
            programs += new
            for program, source in zip(new, sources(tree, [p.root for p in new])):
                program.key = source and sha256(tools + bytes.fromhex(source)).hexdigest()
            with ThreadPoolExecutor(os.cpu_count()) as pool:
                old = [p for p, ok in zip(new, pool.map(lambda p: p.current(checker, origins), new)) if not ok]
            stale += old
            reports += check(old, tree, directory)
            known = {p.root for p in programs}
            found = dict.fromkeys(name for p in new for name in p.children())
            new = [Program(args.build, name, paths[name]) for name in found if name in paths and name not in known]
        # An error in a file that many programs reach is one error.
        for report in dict.fromkeys(reports):
            print(report.rstrip().replace(str(tree), str(args.tree)), file=sys.stderr)
        checked = [p for p in stale if p.want is not None]
        failed = len(stale) - len(checked)
        missing = share(checked, cache, checker)
        if missing:
            with cache.turn([p.key for p in missing if p.key]):
                # The build before this one may have been of the same source.
                missing = share(missing, cache, checker)
                failed += build(missing, args, tree, directory, cache, checker, steady) if missing else 0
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
