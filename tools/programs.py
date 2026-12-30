"""Build G programs natively and publish the ones that are out of date.

python3 tools/programs.py --build _build --tree src ROOT=PATH...

PATH is the binary under --build, such as tests/hello.g.bin. lang checks every
root, and a root whose program, requirements and compiler are those of the
binary already there is left alone, so an unchanged file keeps its time. The
others go to tools/native-build.py in one batch. A result is published, with
its .g.deps, only if it is the program lang checked. Exit 1 if any root was
refused, with its diagnostic. The files it had stay, out of date. Exit 2 if
the VM failed. --children also builds what the roots can start, and reads
"ROOT PATH" for every program of the tree from standard input. Nothing falls back to C.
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

ROOT = Path(__file__).resolve().parents[1]
LANG = ROOT / "_build/lang"
SEED = ROOT / "_build/native/seed"
COMPILER = SEED / "batch.bin"
COMPILED = SEED / "batch.ok"  # touched when batch.bin was found the same too
TRAILER = 140  # struct sys_program, cell/sys.h
ONE_WRITER = 1  # SYS_BINARY_ONE_WRITER


class Failure(Exception):
    """Nothing can be said of any program."""


def jobs():
    """Cells at once, with twice what the VM gives each to spare for the Mac."""
    ram = os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES")
    return max(1, min(8, os.cpu_count(), ram >> 32))


def toolchain(inputs):
    """Everything besides its source that decides a program's bytes."""
    if not (SEED / "seed.ok").exists():
        raise Failure("no compiler image: run gmake native-seed")
    # The VM boots the image. A make that ended before it leaves one with the
    # compiler of before, and what that builds must not pass for this one's.
    if COMPILER.read_bytes() not in (SEED / "image.cpio").read_bytes():
        raise Failure("the compiler image is older than its compiler: run gmake native-seed")
    files = (COMPILER, inputs / "target.bin", inputs / "guest/sdk", inputs / "linker/runtime.bin")
    return b"".join(sha256(path.read_bytes()).digest() for path in files)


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

    def children(self):
        """The programs it can start, by name."""
        lines = map(str.split, self.want.decode().splitlines()[1:]) if self.want is not None else ()
        return [name for kind, _, name in lines if kind == "prog"]

    def key(self, tools):
        return sha256(tools + self.root.encode() + b"\n" + self.want).hexdigest()

    def current(self, tools):
        try:
            key, digest = self.record.read_text().split()
            return (key == self.key(tools) and self.deps.read_bytes() == self.want
                    and sha256(self.binary.read_bytes()).hexdigest() == digest)
        except (OSError, ValueError):
            return False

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

    def publish(self, image, tools):
        """Replace the pair under a lock, since two builds may finish at once."""
        for path in (self.binary, self.record):
            path.parent.mkdir(parents=True, exist_ok=True)
        lock = os.open(self.binary.parent, os.O_RDONLY)
        try:
            flock(lock, LOCK_EX)
            digest = sha256(image).hexdigest()
            for path, data in ((self.deps, self.want), (self.binary, image),
                               (self.record, f"{self.key(tools)} {digest}\n".encode())):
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
    inputs = args.inputs or args.build / "native"
    programs = [Program(args.build, *text.split("=", 1)) for text in args.program]
    paths = dict(line.split() for line in sys.stdin) if args.children else {}
    tools = toolchain(inputs)
    with tempfile.TemporaryDirectory(dir=args.build, prefix="programs.") as tmp:
        directory = Path(tmp)
        with ThreadPoolExecutor(os.cpu_count()) as pool:
            reports = []
            while len(reports) < len(programs):
                new = programs[len(reports):]
                reports += pool.map(lambda p: p.check(args.tree, directory), new)
                known = {p.root for p in programs}
                found = dict.fromkeys(name for p in new for name in p.children())
                programs += [Program(args.build, name, paths[name]) for name in found if name in paths and name not in known]
            # An error in a file that many programs reach is one error.
            for report in dict.fromkeys(r for p, r in zip(programs, reports) if p.want is None):
                print(report.rstrip(), file=sys.stderr)
            checked = [p for p in programs if p.want is not None]
            failed = len(programs) - len(checked)
            stale = [p for p, ok in zip(checked, pool.map(lambda p: p.current(tools), checked)) if not ok]
        if stale:
            print(f"native {stale[0].root}" if len(stale) == 1 else f"native {len(stale)} programs of {args.tree}", flush=True)
            built = compile_batch(["--tree", args.tree, "--inputs", inputs, "--out", directory,
                                   "--jobs", str(min(jobs(), len(stale))), *(p.root for p in stale)])
        for program in stale:
            result = directory / (program.root + ".bin")
            if result.exists():
                image = result.read_bytes()
                why = program.admit(image)
                if why is None:
                    program.publish(image, tools)
                    continue
                print(f"{program.root}: {why}", file=sys.stderr)
            failed += 1
        if stale and built not in (0, 1):
            raise Failure("the build ended early")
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
