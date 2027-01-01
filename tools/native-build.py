"""Compile G programs with the G compiler in a minimal Garden VM.

python3 tools/native-build.py --tree src --inputs _build/native --out DIR ROOT...

Boot the image that `gmake native-seed` builds and give it the tree's files
and the names of the roots. One cell there reads the files that each root
consults and prepares its source, which compiles in a cell of its own. A root
leaves ROOT.bin or, if it or a file it consults is refused, its compiler cell
dies or the job passes its deadline, ROOT.err with the reason. A file that no
root consults is not checked. Exit 0 if all were built, 1 if
any has an .err and 2 if the VM or this driver failed. A root that had not
finished by then has neither file.

--inputs names the target: target.bin, guest/sdk and linker/runtime.bin. A
.bin is what the compiler returned. The caller admits it.

--connect takes the peer socket of a VM that somebody else booted with the
compiler image, such as host/firecracker/run.py. They judge its end, and its
console tells a cell that ran out of memory from one with a fault.

--keep leaves the VM up for the next build that names the same FILE, which
records it. A VM made of anything else than this build's image, kernel, runner
and options is replaced, and one that another build is using is left alone.
Where FILE cannot be written, this build has a VM of its own.
One with a job refused or failed ends with its batch, and any other after ten
minutes without one.
"""
import argparse
from fcntl import LOCK_EX, LOCK_NB, flock
from hashlib import sha256
import os
from pathlib import Path
import re
import shutil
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
SOURCE_MAX = 20 << 20  # SOURCE_IMPORT_MAX, lang/mirror_format.h
DIAGNOSTIC_MAX = 65536
FAULTED = b"the compiler cell faulted"  # batch.g
SHORTAGE = "a cell ran out of memory: use fewer --jobs or more --memory"
STALLED = 3  # vzrun ended a guest that stalled before Bedrock was up
STARTS = 3  # of the VM. A build that stalls this often has another fault.
STORE_BYTES = 1 << 40  # sparse, as _build/store.img: Bedrock opens a store before any cell
IN_USE = "-" * 64  # in the record of a kept VM, where its digest goes
LOCAL_PEERPID = 2  # sys/un.h, at level 0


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


def retire(home):
    """End a kept VM, if it has not ended by itself, and remove its files.
    The process is the one that serves its socket, so never another that got
    its number since."""
    if not re.fullmatch(r"/tmp/gbuild-\w+", home):
        return
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as peer:
        try:
            peer.connect(f"{home}/peer")
            pid = peer.getsockopt(0, LOCAL_PEERPID)
            if pid > 1:
                os.kill(pid, signal.SIGKILL)
        except OSError:
            pass
    shutil.rmtree(home, ignore_errors=True)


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
        self.guard = None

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
        if receive(peer, 1) != b"S":
            raise Failure("the compiler image speaks another protocol than this driver")

    def watch(self, pid):
        """End a VM that was to be kept if this driver ends first, however it
        does. Only a word from release() spares it."""
        self.guard = subprocess.Popen(["/bin/sh", "-c", 'read -r word || kill -9 "$0"', str(pid)], stdin=subprocess.PIPE,
                                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)

    def release(self, word=b"keep\n"):
        if self.guard:
            self.guard.communicate(word)
            self.guard = None

    def start(self, tmp, log, keep=False):
        """Start the VM and return its connection, once the batch cell has
        said that it is there. macOS can refuse a guest's first console
        bytes, and that guest never gets further (docs/vzrun.md 8). It has
        done nothing yet, so start another."""
        args = self.args
        path, disk = f"{tmp}/peer", f"{tmp}/store"
        with open(disk, "wb") as f:
            f.truncate(STORE_BYTES)
        environ = {name: value for name, value in os.environ.items() if name != "GARDEN_BOOT_PARENT"}
        if not keep:
            environ["GARDEN_BOOT_PARENT"] = str(os.getpid())  # it ends with this driver
        for left in reversed(range(STARTS)):
            self.vm = subprocess.Popen(
                [SEED / "vzrun", KERNEL, args.image, LINE, str(self.memory()), str(min(args.jobs, os.cpu_count())),
                 f"disk={disk}", f"peer={path}", "timeout=86400"],
                stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT, env=environ, start_new_session=keep)
            if keep:
                self.release()  # of one that stalled, and has ended
                self.watch(self.vm.pid)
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

    def memory(self):
        """Home alone needs over 384. Memory the guest leaves alone costs the Mac nothing."""
        return self.args.memory or 2048 * self.args.jobs

    def stalled(self):
        try:
            return self.vm.wait(timeout=5) == STALLED
        except subprocess.TimeoutExpired:
            return False

    def exchange(self, peer):
        # The guest ends a job at its deadline. Only this limits the cell that
        # prepares the source.
        peer.settimeout(self.args.deadline + 60)
        sender = threading.Thread(target=self.send, args=(peer, self.names()), daemon=True)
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

    def end(self, peer):
        """Tell the VM that this was its last batch, and wait until it is gone."""
        peer.sendall(b"E")
        # A service in between takes a client that hung up for one that is
        # gone, and drops its last byte.
        peer.settimeout(60)
        try:
            while peer.recv(1):
                pass
        except ConnectionResetError:
            pass

    def judge(self, peer, log):
        """End the VM. Its console then says whether the answers count."""
        self.end(peer)
        if self.vm and self.vm.wait(timeout=60) != 0:
            raise Failure(f"the VM ended with status {self.vm.returncode}")
        log.seek(0)
        if b"batch: done" not in log.read():
            raise Failure("the batch cell did not finish")
        if self.shortage(log):
            raise Failure(SHORTAGE)

    def explain(self, error, log):
        """The failure to report, after what the VM said."""
        short = self.shortage(log)
        log.seek(0)
        sys.stderr.write(log.read().decode(errors="replace")[-8000:])
        return Failure(SHORTAGE if short else error)

    def once(self):
        """A VM for this batch alone."""
        with tempfile.TemporaryDirectory(dir="/tmp", prefix="gbuild-") as tmp, tempfile.TemporaryFile() as log:
            try:
                with self.start(tmp, log) as peer:
                    self.exchange(peer)
                    self.judge(peer, log)
            except (Failure, OSError, subprocess.TimeoutExpired) as error:
                raise self.explain(error, log) from None
            finally:
                if self.vm and self.vm.poll() is None:
                    self.vm.kill()
                    self.vm.wait()
                if self.args.log:
                    log.seek(0)
                    self.args.log.write_bytes(log.read())

    def made_of(self):
        """All that decides what a VM of this build answers."""
        digest = sha256(repr((LINE, self.memory(), self.args.jobs)).encode())
        for path in (Path(__file__), SEED / "vzrun", KERNEL, self.args.image):
            digest.update(sha256(path.read_bytes()).digest())
        return digest.hexdigest()

    def resume(self, home):
        """A connection to the kept VM, or None if it has ended."""
        peer = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            peer.settimeout(10)
            peer.connect(f"{home}/peer")
            self.watch(peer.getsockopt(0, LOCAL_PEERPID))
            peer.sendall(b"K")
            self.greet(peer)
            return peer
        except (Failure, OSError):
            peer.close()
            self.release(b"")
            return None

    def keep(self):
        """The VM that a build before this one left, or one to leave. The lock
        on the record is held for as long as the VM is in use. The record then
        fits no build, so one that dies leaves nothing to take over."""
        record, home, peer, kept = None, "", None, False
        try:
            try:
                record = os.open(self.args.keep, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
                flock(record, LOCK_EX | LOCK_NB)
            except OSError:  # in use, or there is no place for a record
                self.args.jobs = min(self.args.jobs, len(self.roots))
                return self.once()
            want = self.made_of()
            made, _, home = os.pread(record, 256, 0).decode(errors="replace").partition(" ")
            if made == want:
                os.pwrite(record, IN_USE.encode(), 0)
                peer = self.resume(home)
            if not peer:
                retire(home)
                home = tempfile.mkdtemp(dir="/tmp", prefix="gbuild-")
                os.ftruncate(record, 0)
                os.pwrite(record, f"{IN_USE} {home}".encode(), 0)
            with open(f"{home}/log", "a+b") as log:
                try:
                    if not peer:
                        peer = self.start(home, log, keep=True)
                        # It read the files meanwhile. Keep it only for what they still are.
                        want = want if self.made_of() == want else None
                    self.exchange(peer)
                    if want and not self.refused:
                        self.release()
                        os.pwrite(record, want.encode(), 0)
                        kept = True
                    else:
                        self.judge(peer, log)
                        self.release()  # it has ended
                except (Failure, OSError, subprocess.TimeoutExpired) as error:
                    raise self.explain(error, log) from None
        finally:
            if peer:
                peer.close()
            if not kept:
                self.release(b"")  # ends the VM
                retire(home)
            if record is not None:
                os.close(record)

    def run(self):
        if self.args.connect:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as peer:
                peer.settimeout(60)
                peer.connect(str(self.args.connect))
                self.greet(peer)
                self.exchange(peer)
                self.end(peer)
        elif self.args.keep:
            self.keep()
        else:
            self.once()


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
    parser.add_argument("--keep", type=Path, metavar="FILE", help="use the VM that FILE records, and leave one there")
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
        if args.connect and (args.image or args.memory or args.log or args.keep):
            raise Failure("--connect takes a VM as it is, without --image, --memory, --log or --keep")
        if args.keep and args.log:
            raise Failure("--keep has one console for all its batches, so no --log")
        if not args.connect and not args.image and not (SEED / "seed.ok").exists():
            raise Failure("no compiler image: run gmake native-seed")
        args.image = args.image or SEED / "image.cpio"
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
