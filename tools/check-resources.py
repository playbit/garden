"""Check that each bound resource line of a G source tree names its file.

A `resource` declaration binds a name to a file's bytes by their SHA-256
and length, and init starts a binary with those bytes or not at all
(docs/file_system.md, "G source assets and `resource`"). A file of the
tree that was edited without its line is said here, with the line to
write. A line whose file the tree does not hold is left alone: its bytes
are another store's.
"""
import hashlib
from pathlib import Path
import re
import sys

BOUND = re.compile(r'^resource (\w+) "([^"]+)" = v1 "[0-9a-f]{64}" \d+$')
root = Path(sys.argv[1])
stale = 0
for source in sorted(root.rglob("*.g")):
    for number, line in enumerate(source.read_text().splitlines(), 1):
        match = BOUND.match(line)
        if not match or not (root / match[2]).is_file():
            continue
        payload = (root / match[2]).read_bytes()
        digest = hashlib.sha256(payload).hexdigest()
        bound = f'resource {match[1]} "{match[2]}" = v1 "{digest}" {len(payload)}'
        if line != bound:
            print(f"{source}:{number}: {root / match[2]} is not the bytes this line names. Write:\n{bound}", file=sys.stderr)
            stale += 1
sys.exit(1 if stale else 0)
