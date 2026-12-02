"""Publish one rebuilt C program, or reconcile this target's full source mirror."""
from fcntl import flock, LOCK_EX
from hashlib import sha256
import os
from pathlib import Path
import re
import sys
from tempfile import TemporaryDirectory

single = sys.argv[1] == "--one"
if single:
    stamp, incoming, target = map(Path, sys.argv[2:])
    binaries = [target]
else:
    stamp = Path(sys.argv[1])
    binaries = list(map(Path, sys.argv[2:]))
directory = Path("src/c")
directory.mkdir(exist_ok=True)

# Check all names and read all candidates before changing any published
# identity. The full mirror and one-app binary installations share this lock.
directory_fd = os.open(directory, os.O_RDONLY)
try:
    flock(directory_fd, LOCK_EX)
    entries = {}
    for binary in binaries:
        # A binary is a namespace component (lang/tree.c, NAME_MAX_BYTES).
        if not re.fullmatch(r"[a-z][a-z0-9_]{0,63}", binary.stem):
            sys.exit(f"{binary.stem}: invalid C program name for the source graph")
        leaf = directory / (binary.stem + ".binary.g")
        if leaf in entries:
            sys.exit(f"two C programs name {leaf}")
        if single:
            source = Path(binary.parent.name) / binary.with_suffix(".c").name
            matches = [p for d in ("apps", "tests") for p in Path(d).glob("*.c")
                       if p.name.casefold() == source.name]
            if len(matches) > 1:
                sys.exit(f"two C programs name {leaf}")
            if matches != [source]:
                sys.exit(f"{source}: no C program with this exact name")
        candidate = incoming if single else binary
        entries[leaf] = sha256(candidate.read_bytes()).hexdigest() + "\n"

    existing = set(directory.iterdir())
    aliases = []
    for path in existing:
        canonical = directory / path.name.casefold()
        if (canonical in entries and canonical not in existing and not path.name.endswith(".binary.g")
                and os.path.lexists(canonical) and os.path.samestat(canonical.lstat(), path.lstat())):
            # An unreserved spelling can be a raw resource. Only normalize
            # it when the existing file already contains the requested leaf.
            if (path.is_symlink() or not path.is_file() or path.stat().st_size != 65
                    or path.read_bytes() != entries[canonical].encode()):
                sys.exit(f"{path} occupies the C leaf {canonical}")
            aliases.append((path, canonical))

    changed = False
    for path, canonical in aliases:
        path.rename(canonical)
        changed = True
    if single:
        incoming.replace(target)
    for obsolete in existing:
        if not obsolete.name.endswith(".binary.g"):
            continue
        if single and obsolete.name.casefold() != target.stem + ".binary.g":
            continue
        if obsolete not in entries:
            obsolete.unlink()
            changed = True
    for leaf, content in entries.items():
        if leaf.exists() and leaf.read_text() == content:
            continue
        with TemporaryDirectory(dir=directory, prefix=".") as temp:
            staging = Path(temp) / leaf.name
            staging.write_text(content)
            staging.replace(leaf)
        changed = True
    if changed or not stamp.exists():
        stamp.touch()
finally:
    os.close(directory_fd)
