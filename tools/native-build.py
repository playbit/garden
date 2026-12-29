"""Compile G programs with the G compiler in a minimal Garden VM.

python3 tools/native-build.py --tree src --inputs _build/native --out DIR ROOT...

Freeze every root from one import of the tree, boot the image that
`gmake native-seed` builds and compile each root in a cell of its own. A root
leaves ROOT.bin or, if it is refused, its compiler cell dies or the job passes
its deadline, ROOT.err with the reason. Exit 0 if all were built, 1 if any has
an .err and 2 if the VM or this driver failed. A root that had not finished
by then has neither file. Nothing here falls back to C.

--inputs names the target: target.bin, guest/sdk and linker/runtime.bin. A
.bin is what the compiler returned. The caller admits it.

--connect gives the peer socket of a VM that runs the compiler image
elsewhere, such as host/firecracker/run.py's. Whoever booted it judges its end.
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
DIAGNOSTIC_MAX = 4000
FAULTED = b"the compiler cell faulted"  # batch.g
SHORTAGE = "a cell ran out of memory: use fewer --jobs or more --memory"
STALLED = 3  # vzrun ended a guest that stalled before Bedrock was up
STARTS = 3  # of the VM. A build that stalls this often has another fault.
STORE_BYTES = 1 << 40  # sparse, as _build/store.img: Bedrock opens a store before any cell


class Failure(Exception):
    """The freezer, the VM or the exchange with it failed. No root is to blame."""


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
        self.target = (inputs / "target.bin").read_bytes()
        self.page = (inputs / "linker/runtime.bin").read_bytes()
        self.objects = (inputs / "guest/sdk").read_bytes()
        if len(self.target) != 34:
            raise Failure(f"{inputs}/target.bin: expected 34 bytes")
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

    def send(self, peer, freezer):
        """Pass the frozen sources on as they are read, in order."""
        try:
            for index in range(len(self.roots)):
                header = freezer.stdout.read(8)
                if len(header) != 8:
                    raise Failure("the source freezer stopped early")
                status, size = struct.unpack("<II", header)
                source = freezer.stdout.read(size)
                if len(source) != size:
                    raise Failure("the source freezer stopped early")
                if status:
                    self.finish(index, ".err", source)
                    continue
                # struct native_request, apps/source_native.h. An application,
                # with its writer interface left for the caller to check.
                request = struct.pack("<34sBBIII56x", self.target, 1, 2, size, len(self.page), len(self.objects)) + source
                peer.sendall(struct.pack("<II", index, len(request)) + request)
            peer.sendall(bytes(8))
        except (Failure, OSError) as error:
            self.error = self.error or error
            # Wake the receiver. It reports this error.
            try:
                peer.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

    def start(self, tmp, disk, log):
        """Start the VM and return its connection, once the batch cell has
        said that it is there. macOS can refuse a guest's first console
        bytes, and that guest never gets further (docs/vzrun.md 8). It has
        done nothing yet, so start another."""
        args = self.args
        if args.connect:
            peer = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            peer.settimeout(60)
            peer.connect(str(args.connect))
            if receive(peer, 1) != b"R":
                raise Failure("the compiler image speaks another protocol than this driver")
            return peer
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
                if receive(peer, 1) != b"R":
                    raise Failure("the compiler image speaks another protocol than this driver")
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

    def exchange(self, peer, freezer):
        # The guest ends a job at its deadline, so a longer silence is the VM's.
        peer.settimeout(self.args.deadline + 60)
        support = self.page + self.objects
        peer.sendall(struct.pack("<III", len(support), self.args.jobs, self.args.deadline) + support)
        sender = threading.Thread(target=self.send, args=(peer, freezer), daemon=True)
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
        with tempfile.TemporaryDirectory(dir="/tmp", prefix="gbuild-") as tmp, tempfile.TemporaryFile() as log:
            disk = Path(tmp) / "store"
            with disk.open("wb") as f:
                f.truncate(STORE_BYTES)
            with tempfile.TemporaryFile() as errors:
                freezer = subprocess.Popen([SEED / "freeze", args.tree, *self.roots], stdout=subprocess.PIPE, stderr=errors)
                try:
                    if not freezer.stdout.peek(1):
                        status = freezer.wait()
                        errors.seek(0)
                        report = errors.read()
                        if status != 1:
                            raise Failure(f"the source freezer ended with status {status}")
                        # The tree itself was refused. No root can be built from it.
                        for index in range(len(self.roots)):
                            self.finish(index, ".err", report)
                        return
                    with self.start(tmp, disk, log) as peer:
                        self.exchange(peer, freezer)
                        if args.connect:
                            return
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
                    errors.seek(0)
                    sys.stderr.write(errors.read().decode(errors="replace"))
                    raise Failure(SHORTAGE if short else error) from None
                finally:
                    for process in (freezer, self.vm):
                        if process and process.poll() is None:
                            process.kill()
                            process.wait()
                    freezer.stdout.close()
                    if args.log:
                        log.seek(0)
                        args.log.write_bytes(log.read())


def main():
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
    args = parser.parse_args()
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
