"""Write the public blob catalog carried by the Garden image."""
from pathlib import Path
import struct
import sys

from blobid import blob_id

assets = [Path(path).read_bytes() for path in sys.argv[2:]]
output = Path(sys.argv[1])
with output.open("wb") as catalog:
    catalog.write(struct.pack("<8sQ", b"GRNSYS2", len(assets)))
    for payload in assets:
        catalog.write(struct.pack("<Q32s", len(payload), blob_id(payload)))
    for payload in assets:
        catalog.write(payload)
