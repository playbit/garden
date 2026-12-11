"""Check the no-filesystem and two-reader consoles from docs/running.md."""
from pathlib import Path
import re
import sys

offline, cold = (Path(path).read_text() for path in sys.argv[1:])
assert "installed no filesystem fallback" in offline and "sv: cell 0: exit 0:" in offline
assert "installed origin " not in offline
prefix, found, after = cold.partition("installed lengths before first byte 36174296 5038236")
assert found and "installed origin " not in prefix
reads = re.findall(r"^installed origin ([0-9a-f]{64}) (\d+)$", after, re.M)
assert len({digest for digest, _ in reads}) == len(reads) == 6, reads
assert sorted(int(size) for _, size in reads) == [64, 64, 96, 576, 2097152, 2097152], reads
assert re.search(r"^installed shared cold ns \d+ \d+ warm ns \d+$", after, re.M)
assert "sv: cell 1: exit 0:" in after
print("Two cold readers shared both first chunks. A warm reader issued no origin request.")
