"""Compile G programs with the G compiler in a minimal Garden VM.

python3 tools/native-build.py --tree src --inputs _build/native --out DIR ROOT...

Boot the image that `gmake native-seed` builds and give it the tree's files
and the names of the roots. One cell there reads the tree and prepares the
source of each root, which compiles in a cell of its own. A root leaves
ROOT.bin or, if it or the tree is refused, its compiler cell dies or the job
passes its deadline, ROOT.err with the reason. Exit 0 if all were built, 1 if
any has an .err and 2 if the VM or this driver failed. A root that had not
finished by then has neither file.

--inputs names the target: target.bin, guest/sdk and linker/runtime.bin. A
.bin is what the compiler returned. The caller admits it.

--connect takes the peer socket of a VM that somebody else booted with the
compiler image, such as host/firecracker/run.py. They judge its end, and its
console tells a cell that ran out of memory from one with a fault.
"""
import argparse
import os
from pathlib import Path
import re
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import traceback

ROOT = Path(__file__).resolve().parents[1]
SEED = ROOT / "_build/native/seed"
KERNEL = ROOT / "_build/linux/Image"
LINE = "console=hvc0 driver_async_probe=virtio-pci peer=0 first=1 -- /batch /first"
PROGRAM_MAX = 4 << 20  # sys.compiler.linker.PROGRAM_MAX
SOURCE_MAX = 16 << 20  # SOURCE_IMPORT_MAX, lang/mirror_format.h
DIAGNOSTIC_MAX = 65536
HEADER = 104  # struct native_request, apps/source_native.h
FAULTED = b"the compiler cell faulted"  # batch.g
SHORTAGE = "a cell ran out of memory: use fewer --jobs or more --memory"
STALLED = 3  # vzrun ended a guest that stalled before Bedrock was up
STARTS = 3  # of the VM. A build that stalls this often has another fault.
STORE_BYTES = 1 << 40  # sparse, as _build/store.img: Bedrock opens a store before any cell


class Failure(Exception):
    """The VM or the exchange with it failed. No root is to blame."""


def frames(tree):
    """The tree's G files as struct source_file frames (lang/mirror_format.h),
    breadth first and in byte order, as lang/dir.c reads a tree. A name that
    begins with "." and the leaf of a C binary are not source."""
    data, dirs = bytearray(), [tree]
    for parent in dirs:
        for path in sorted(parent.iterdir(), key=lambda path: os.fsencode(path.name)):
            if path.name.startswith("."):
                continue
            if path.is_dir():
                if len(dirs) > 4096 or len(path.relative_to(tree).parts) > 64:
                    raise Failure(f"{path}: too many directories")  # or a link to one above
                dirs.append(path)
            elif path.suffix == ".g" and not path.name.endswith(".binary.g"):
                if not path.is_file():
                    raise Failure(f"{path}: not a file")
                name, body = os.fsencode(path.relative_to(tree)), path.read_bytes()
                data += struct.pack("<II", len(name), len(body)) + name + body
                data += bytes(-len(data) % 8)
                if len(data) > SOURCE_MAX:
                    raise Failure(f"{tree}: more than {SOURCE_MAX} bytes of source")
    return bytes(data)


def receive(peer, size):
    data = bytearray()
    while len(data) < size:
        chunk = peer.recv(min(size - len(data), 1 << 20))
        if not chunk:
            raise Failure("the VM closed the connection")
        data += chunk
    return bytes(data)


def connect(path, vm):
    deadline = time.monotonic() + 30
    while True:
        peer = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            peer.connect(path)
            return peer
        except (FileNotFoundError, ConnectionRefusedError):
            peer.close()
            if vm.poll() is not None or time.monotonic() >= deadline:
                raise Failure("the VM did not start") from None
            time.sleep(.02)


class Batch:
    def __init__(self, args):
        self.args, self.roots = args, args.root
        inputs = args.inputs
        target = (inputs / "target.bin").read_bytes()
        page = (inputs / "linker/runtime.bin").read_bytes()
        objects = (inputs / "guest/sdk").read_bytes()
        if len(target) != 34:
            raise Failure(f"{inputs}/target.bin: expected 34 bytes")
        # The request of an application with its writer interface left for the
        # caller to check. Each source goes between the header and the rest.
        self.support = struct.pack("<34sBBIII56x", target, 1, 2, 0, len(page), len(objects)) + page + objects
        self.base = os.fsencode(args.tree) + b"/"
        self.source = frames(args.tree)
        self.pending = set(range(len(self.roots)))
        self.lock = threading.Lock()
        self.refused = []
        self.error = None
        self.vm = None

    def finish(self, index, suffix, data):
        """Publish a whole file. A reader never sees part of one."""
        with self.lock:
            if index not in self.pending:
                raise Failure(f"answer for job {index}, which is not running")
            self.pending.remove(index)
        path = self.args.out / (self.roots[index] + suffix)
        part = path.with_name(f".{path.name}.{os.getpid()}")
        part.write_bytes(data)
        part.replace(path)
        if suffix == ".err":
            self.refused.append(path)
            print(f"{self.roots[index]}: {data.decode(errors='replace').rstrip()}", file=sys.stderr)

    def names(self):
        """The source, then the names."""
        args = self.args
        yield struct.pack("<IIIII", len(self.support), len(self.base), len(self.source), args.jobs, args.deadline)
        yield self.support + self.base + self.source
        for index, root in enumerate(self.roots):
            yield struct.pack("<II", index, len(root)) + root.encode()

    def frozen(self):
        """The records of each root, prepared in C. The pinned seed cannot
        prepare source and builds only this checkout's compiler from these."""
        run = subprocess.run([SEED / "freeze", self.args.tree, *self.roots], capture_output=True)
        # Status 1 is a tree that was refused, with the report alone.
        if run.returncode not in (0, 1) or bool(run.returncode) == bool(run.stdout):
            sys.stderr.write(run.stderr.decode(errors="replace"))
            raise Failure(f"the source freezer ended with status {run.returncode}")
        support, data = self.support[HEADER:], run.stdout
        jobs = [struct.pack("<III", len(support), self.args.jobs, self.args.deadline) + support]
        for index in range(len(self.roots)):
            if run.returncode:
                self.finish(index, ".err", run.stderr)
                continue
            status, size = struct.unpack("<II", data[:8]) if len(data) >= 8 else (0, 0)
            source, data = data[8:8 + size], data[8 + size:]
            if not size or len(source) != size:
                raise Failure("the source freezer stopped early")
            if status:
                self.finish(index, ".err", source)
                continue
            request = self.support[:36] + struct.pack("<I", size) + self.support[40:HEADER] + source
            jobs.append(struct.pack("<II", index, HEADER + size) + request)
        return jobs

    def send(self, peer, parts):
        """Send a batch while the answers arrive."""
        try:
            for part in parts:
                peer.sendall(part)
            peer.sendall(bytes(8))
        except OSError as error:
            self.error = self.error or error
            # Wake the receiver. It reports this error.
            try:
                peer.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

    def greet(self, peer):
        greeting = receive(peer, 1)
        if greeting not in (b"S", b"R"):
            raise Failure("the compiler image speaks another protocol than this driver")
        self.records = greeting == b"R"

    def start(self, tmp, disk, log):
        """Start the VM and return its connection, once the batch cell has
        said that it is there. macOS can refuse a guest's first console
        bytes, and that guest never gets further (docs/vzrun.md 8). It has
        done nothing yet, so start another."""
        args = self.args
        for left in reversed(range(STARTS)):
            path = f"{tmp}/peer{left}"
            self.vm = subprocess.Popen(
                [SEED / "vzrun", KERNEL, args.image, LINE, str(args.memory), str(min(args.jobs, os.cpu_count())),
                 f"disk={disk}", f"peer={path}", "timeout=86400"],
                stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT,
                env=os.environ | {"GARDEN_BOOT_PARENT": str(os.getpid())})  # it ends with this driver
            peer = None
            try:
                peer = connect(path, self.vm)
                peer.settimeout(60)
                self.greet(peer)
                return peer
            except (Failure, OSError):
                if peer:
                    peer.close()
                if not left or not self.stalled():
                    raise
                print("native-build: the VM stalled before Bedrock was up, starting another", file=sys.stderr)

    def stalled(self):
        try:
            return self.vm.wait(timeout=5) == STALLED
        except subprocess.TimeoutExpired:
            return False

    def exchange(self, peer):
        # The guest ends a job at its deadline. Only this limits the cell that
        # prepares the source.
        peer.settimeout(self.args.deadline + 60)
        parts = self.frozen() if self.records else self.names()
        sender = threading.Thread(target=self.send, args=(peer, parts), daemon=True)
        sender.start()
        try:
            while True:
                index, status, size = struct.unpack("<III", receive(peer, 12))
                if status == 2:
                    break
                if status > 2 or not 0 < size <= (DIAGNOSTIC_MAX if status else PROGRAM_MAX):
                    raise Failure("malformed answer from the VM")
                self.finish(index, ".err" if status else ".bin", receive(peer, size))
            sender.join()
            if self.error or self.pending:
                raise Failure("the VM ended the batch early")
            peer.sendall(b"E")
        except (Failure, OSError) as error:
            raise self.error or error

    def shortage(self, log):
        """A compiler cell without memory faults. That refuses no program."""
        log.seek(0)
        if not re.search(rb"Bedrock has no RAM for|memcreate failed", log.read()):
            return False
        for path in self.refused:
            if path.exists() and path.read_bytes() == FAULTED:
                path.unlink()
        return True

    def run(self):
        args = self.args
        if args.connect:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as peer:
                peer.settimeout(60)
                peer.connect(str(args.connect))
                self.greet(peer)
                self.exchange(peer)
            return
        with tempfile.TemporaryDirectory(dir="/tmp", prefix="gbuild-") as tmp, tempfile.TemporaryFile() as log:
            disk = Path(tmp) / "store"
            with disk.open("wb") as f:
                f.truncate(STORE_BYTES)
            try:
                with self.start(tmp, disk, log) as peer:
                    self.exchange(peer)
                    if self.vm.wait(timeout=60) != 0:
                        raise Failure(f"the VM ended with status {self.vm.returncode}")
                log.seek(0)
                if b"batch: done" not in log.read():
                    raise Failure("the batch cell did not finish")
                if self.shortage(log):
                    raise Failure(SHORTAGE)
            except (Failure, OSError, subprocess.TimeoutExpired) as error:
                short = self.shortage(log)
                log.seek(0)
                sys.stderr.write(log.read().decode(errors="replace")[-8000:])
                raise Failure(SHORTAGE if short else error) from None
            finally:
                if self.vm and self.vm.poll() is None:
                    self.vm.kill()
                    self.vm.wait()
                if args.log:
                    log.seek(0)
                    args.log.write_bytes(log.read())


def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--tree", type=Path, default=Path("src"))
    parser.add_argument("--inputs", type=Path, default=Path("_build/native"))
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--jobs", type=int, default=4, help="compiler cells at once, 1 to 16")
    parser.add_argument("--memory", type=int, help="the VM's MiB, 2048 for each job if not given")
    parser.add_argument("--deadline", type=int, default=120, help="seconds for one root")
    parser.add_argument("--image", type=Path, help="a compiler image other than the one gmake native-seed builds")
    parser.add_argument("--connect", type=Path, help="the peer socket of a VM that is already running")
    parser.add_argument("--log", type=Path, help="keep the VM's console here")
    parser.add_argument("root", nargs="+", help="a qualified function, such as tests.hello.main")
    args = parser.parse_args(arguments)
    for name in args.root:
        if not re.fullmatch(r"[A-Za-z_]\w*(\.[A-Za-z_]\w*)*", name, re.ASCII):
            parser.error(f"{name}: not a qualified function name")
    for end in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(end, lambda *_: sys.exit(2))
    try:
        # Whatever ends this run early, no earlier result can pass for its own.
        args.out.mkdir(parents=True, exist_ok=True)
        for name in args.root:
            for suffix in (".bin", ".err"):
                (args.out / (name + suffix)).unlink(missing_ok=True)
        if len(set(args.root)) != len(args.root):
            raise Failure("a root is named twice")
        if not 1 <= args.jobs <= 16 or not 1 <= args.deadline <= 3600:
            raise Failure("--jobs is 1 to 16 and --deadline 1 to 3600")
        if args.connect and (args.image or args.memory or args.log):
            raise Failure("--connect takes a VM as it is, without --image, --memory or --log")
        if not args.connect and not args.image and not (SEED / "seed.ok").exists():
            raise Failure("no compiler image: run gmake native-seed")
        args.image = args.image or SEED / "image.cpio"
        # Home alone needs over 384. Memory the guest leaves alone costs the Mac nothing.
        args.memory = args.memory or 2048 * args.jobs
        batch = Batch(args)
        batch.run()
    except (Failure, OSError) as error:
        print(f"native-build: {error}", file=sys.stderr)
        return 2
    except Exception:  # a defect here must not read as status 1, a refused root
        traceback.print_exc()
        return 2
    return 1 if batch.refused else 0


if __name__ == "__main__":
    raise SystemExit(main())
