"""Write the public resource catalog carried by the Garden image."""
import hashlib
from pathlib import Path
import struct
import sys

assets = [Path(path).read_bytes() for path in sys.argv[2:]]
output = Path(sys.argv[1])
with output.open("wb") as catalog:
    catalog.write(struct.pack("<8sQ", b"GRNSYS1", len(assets)))
    for payload in assets:
        catalog.write(struct.pack("<Q32s", len(payload), hashlib.sha256(payload).digest()))
    for payload in assets:
        catalog.write(payload)
