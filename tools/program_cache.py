"""Programs that any tree of this person built, and two large builds at a time.

An entry is one file named by its key, which tools/programs.py makes from all
that decides a program's bytes. It holds a digest of the key and the image,
then the image, and appears whole. One that is missing, cut short, damaged or
evicted is a miss. A key's owner still checks the program it gets.

The directory is the person's own and closed to others, as whoever writes
there can put code in a development build. Nothing leaves the Mac. No process
serves it: writers take turns by a lock on the directory, which the kernel
releases with them, and readers need none.
"""
from contextlib import contextmanager
from fcntl import LOCK_EX, LOCK_NB, flock
from hashlib import sha256
import os
from pathlib import Path
import re
import stat
import sys

HOME = "~/Library/Caches/garden-programs"
BUDGET = 1 << 30  # bytes on disk: ten trees with every test
ENTRY_MAX = 32 + (4 << 20)  # a digest and sys.compiler.linker.PROGRAM_MAX
TURNS = 2  # large builds at once: each VM takes a GiB and up to eight CPUs
BLOCK = 4096  # what APFS allocates by


def seal(key, image):
    return sha256(key.encode() + image).digest()


def warn(why):
    print(f"programs: building without the shared programs: {why}", file=sys.stderr)


class Cache:
    def __init__(self, path, budget=BUDGET):
        self.path, self.budget = path, budget

    @classmethod
    def open(cls):
        """The person's cache, or one that holds nothing."""
        name = os.environ.get("GARDEN_PROGRAM_CACHE", HOME)
        if not name:
            return cls(None)
        path = Path(name).expanduser()
        try:
            path.mkdir(mode=0o700, parents=True, exist_ok=True)
            about = path.lstat()
        except OSError as error:
            warn(error)
            return cls(None)
        if not stat.S_ISDIR(about.st_mode) or about.st_uid != os.geteuid() or about.st_mode & 0o077:
            warn(f"{path} is not a directory that only you can open")
            return cls(None)
        return cls(path)

    def get(self, key):
        """The image, or None."""
        if not self.path:
            return None
        try:
            with open(self.path / key, "rb", opener=lambda name, flags: os.open(name, flags | os.O_NOFOLLOW)) as file:
                data = file.read(ENTRY_MAX + 1)
                if len(data) > ENTRY_MAX or data[:32] != seal(key, data[32:]):
                    return None
                os.utime(file.fileno())  # eviction takes the longest unused
                return data[32:]
        except OSError:
            return None

    def put(self, images):
        """Add images by key, first making room for each."""
        if not self.path or not images:
            return
        try:
            lock = os.open(self.path, os.O_RDONLY)
        except OSError as error:
            return warn(error)
        try:
            flock(lock, LOCK_EX)
            held = {}
            for entry in os.scandir(self.path):
                if re.fullmatch("[0-9a-f]{64}", entry.name):
                    about = entry.stat(follow_symlinks=False)
                    held[entry.name] = about.st_mtime_ns, about.st_blocks * 512
                elif entry.name.startswith(".part"):
                    os.unlink(entry.path)  # of a writer that was stopped, since this one has the lock
            held = dict(sorted(held.items(), key=lambda entry: entry[1]))  # the longest unused first
            room = self.budget - sum(size for _, size in held.values())
            for key, image in images.items():
                size = -(-(32 + len(image)) // BLOCK) * BLOCK
                if size > self.budget:
                    continue
                room += held.pop(key, (0, 0))[1]  # a damaged one, or another build's just now
                while room < size and held:
                    name = next(iter(held))
                    os.unlink(self.path / name)
                    room += held.pop(name)[1]
                if room < size:
                    break  # the rest is this batch's own
                part = self.path / ".part"
                part.write_bytes(seal(key, image) + image)
                part.replace(self.path / key)
                room -= size
        except OSError as error:
            warn(error)
        finally:
            os.close(lock)

    @contextmanager
    def turn(self, keys):
        """Hold one of this person's large builds while it compiles these keys.
        The smallest picks which. So two trees that miss much the same
        programs most often meet, and the second finds them here. The kernel
        ends the turn with this process, and the VM follows by itself. A build
        of one program takes one CPU and waits for nobody."""
        lock = None
        if self.path and len(keys) > 1:
            try:
                lock = os.open(self.path / f"turn{int(min(keys), 16) % TURNS}", os.O_RDWR | os.O_CREAT, 0o600)
                try:
                    flock(lock, LOCK_EX | LOCK_NB)
                except BlockingIOError:
                    print(f"native waits for another build, process {os.pread(lock, 20, 0).decode(errors='replace')}", flush=True)
                    flock(lock, LOCK_EX)
                os.ftruncate(lock, 0)
                os.pwrite(lock, str(os.getpid()).encode(), 0)
            except OSError as error:
                warn(error)
        try:
            yield
        finally:
            if lock is not None:
                os.close(lock)
