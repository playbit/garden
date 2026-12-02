"""Publish one rebuilt C program, or reconcile this target's full source mirror."""
from fcntl import flock, LOCK_EX
from hashlib import sha256
import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

single = sys.argv[1] == "--one"
stamp = Path(sys.argv[2 if single else 1])
binaries = sys.argv[3:] if single else sys.argv[2:]
directory = Path("src/c")
directory.mkdir(exist_ok=True)

# Concurrent one-app builds rename their binaries before entering here. Read
# the installed binary while holding the same lock as the whole-tree builder.
directory_fd = os.open(directory, os.O_RDONLY)
try:
    flock(directory_fd, LOCK_EX)
    entries = set()
    changed = False
    for binary in map(Path, binaries):
        leaf = directory / (binary.stem + ".binary.g")
        if leaf in entries:
            sys.exit(f"two C programs name {leaf}")
        entries.add(leaf)
        content = sha256(binary.read_bytes()).hexdigest() + "\n"
        if leaf.exists() and leaf.read_text() == content:
            continue
        with TemporaryDirectory(dir=directory, prefix=".") as temp:
            staging = Path(temp) / leaf.name
            staging.write_text(content)
            staging.replace(leaf)
        changed = True
    if not single:
        for obsolete in directory.glob("*.binary.g"):
            if obsolete not in entries:
                obsolete.unlink()
                changed = True
    if changed or not stamp.exists():
        stamp.touch()
finally:
    os.close(directory_fd)
