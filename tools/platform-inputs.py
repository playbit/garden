"""Publish the native inputs of sys.garden.main without replacing other source."""
from hashlib import sha256
import os
from pathlib import Path
import re
import sys
from tempfile import TemporaryDirectory

path, bedrock, source = map(Path, sys.argv[1:])
content = (f'const BEDROCK str = "{sha256(bedrock.read_bytes()).hexdigest()}"\n'
           f'const SOURCE str = "{sha256(source.read_bytes()).hexdigest()}"\n').encode()

# A different spelling on a case-insensitive volume may name a raw resource.
if os.path.lexists(path):
    if (path.is_symlink() or path not in path.parent.iterdir() or not path.is_file()
            or path.stat().st_size != len(content)):
        sys.exit(f"refusing to replace {path} with generated platform inputs")
    old = path.read_bytes()
    if old == content:
        sys.exit(0)
    if not re.fullmatch(rb'const BEDROCK str = "[0-9a-f]{64}"\nconst SOURCE str = "[0-9a-f]{64}"\n', old):
        sys.exit(f"refusing to replace edited source in {path}")

with TemporaryDirectory(dir=path.parent, prefix=".") as temp:
    staging = Path(temp) / path.name
    staging.write_bytes(content)
    staging.replace(path)
