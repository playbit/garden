"""Pack ordinary payloads and installed range descriptors into the image catalog."""
from pathlib import Path
import hashlib
import struct
import sys

from blobid import blob_id

output, ranges, *files = map(Path, sys.argv[1:])
entries = []
for file in files:
    data = file.read_bytes()
    entries.append((len(data), blob_id(data), data))
for number, line in enumerate(ranges.read_text().splitlines(), 1):
    encoded = line.partition("#")[0].strip()
    if not encoded:
        continue
    try:
        desc = bytes.fromhex(encoded)
    except ValueError as error:
        raise SystemExit(f"{ranges}:{number}: invalid hexadecimal descriptor") from error
    if len(desc) != 64:
        raise SystemExit(f"{ranges}:{number}: expected a 64-byte descriptor")
    magic, length, created, changed, _ = struct.unpack("<8sQqq32s", desc)
    if magic != b"GRDNBLB2" or not 0 < length <= 65536 * 2097152 or created or changed:
        raise SystemExit(f"{ranges}:{number}: invalid public range descriptor")
    entries.append(((1 << 63) | length, hashlib.sha256(desc).digest(), desc))
if len(entries) - len(files) > 8 or len(entries) > 60:
    raise SystemExit("system asset catalog exceeds cell/assets.h limits")
if len({digest for _, digest, _ in entries}) != len(entries):
    raise SystemExit("duplicate system asset")
with output.open("wb") as catalog:
    catalog.write(struct.pack("<8sQ", b"GRNSYS3", len(entries)))
    for length, digest, _ in entries:
        catalog.write(struct.pack("<Q32s", length, digest))
    for _, _, data in entries:
        catalog.write(data)
