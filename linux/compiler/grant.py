"""Package the authenticated build endpoint without a guest LLVM installation."""
import hashlib
from pathlib import Path
import sys

listing, service, guest = map(Path, sys.argv[1:])
# The service reads its object list at startup. G links in its own cell
# from the ordered bundle embedded in Source.
objects = listing.with_suffix(".objects")
objects.write_bytes(b"")
identity = hashlib.sha256(b"garden-native-v1\0")
for path in (service, objects, guest / "sdk", guest.parent / "target.bin", guest.parent / "linker/runtime.bin"):
    identity.update(hashlib.sha256(path.read_bytes()).digest())
digest = listing.with_suffix(".digest")
digest.write_bytes(identity.digest())
listing.write_text(f"""dir /cc 0555 0 0
dir /cc/job 0555 0 0
dir /cc/licenses 0555 0 0
file /cc/licenses/musl.txt linux/compiler/musl-COPYRIGHT 0444 0 0
file /cc-service {service} 0555 0 0
file /cc/objects {objects} 0444 0 0
file /cc-sdk {digest} 0400 0 0
""")
