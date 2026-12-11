"""Bake the pinned driver's translation of Garden's CELL_FLAGS into the helper."""
import json
import os
import shlex
import subprocess
import sys
from pathlib import Path

driver, major, *flags = sys.argv[1:]
command = [driver, "clang", "--no-default-config", *flags, "-ffile-compilation-dir=.",
           "-resource-dir", f"lib/clang/{major}", "-###", "-c", "-x", "c", "-", "-o", "-"]
trace = subprocess.run(command, env={"PATH": "/usr/bin:/bin"}, check=True,
                       stderr=subprocess.PIPE, text=True).stderr
[job] = [shlex.split(line) for line in trace.splitlines() if line.startswith(' "')]
if job[1:3] != ["clang", "-cc1"] or job[-5:] != ["-o", "-", "-x", "c", "-"]:
    sys.exit(f"unexpected compiler job: {trace}")
flags = job[3:-5] + ["-x", "c"]
i = flags.index("-main-file-name")
if flags[i + 1] != "-":
    sys.exit(f"unexpected compiler input: {flags[i + 1]}")
del flags[i:i + 2]
if any(os.path.isabs(s) for s in flags):
    sys.exit(f"absolute build path in installed compiler flags: {flags}")
output = Path("cc1.inc")
contents = "".join(f"{json.dumps(s)},\n" for s in flags)
# A service-only rebuild should not trigger the compiler's full LTO link.
if not output.exists() or output.read_text() != contents:
    output.write_text(contents)
