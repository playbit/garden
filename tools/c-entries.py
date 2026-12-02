"""Publish this target's C program identities in the source mirror."""
from hashlib import sha256
from pathlib import Path
import sys

stamp = Path(sys.argv[1])
directory = Path("src/c")
directory.mkdir(exist_ok=True)
entries = {}
for binary in map(Path, sys.argv[2:]):
    leaf = directory / (binary.stem + ".binary.g")
    if leaf in entries:
        sys.exit(f"two C programs name {leaf}")
    entries[leaf] = sha256(binary.read_bytes()).hexdigest() + "\n"

changed = False
for path, content in entries.items():
    if not path.exists() or path.read_text() != content:
        temporary = path.with_suffix(".tmp")
        temporary.write_text(content)
        temporary.replace(path)
        changed = True
for obsolete in directory.glob("*.binary.g"):
    if obsolete not in entries:
        obsolete.unlink()
        changed = True
if changed or not stamp.exists():
    stamp.touch()
