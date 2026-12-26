#!/usr/bin/env python3
"""Stage using an unmodified checkout, then boot the populated store in the current checkout."""
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import uuid

from compiler_checks import no_compiler

base, profile = (Path(p).resolve() for p in sys.argv[1:])
here = Path.cwd()
fixture = "bootstrap/offline"
profile.mkdir(exist_ok=True, parents=True)
disk = profile / "fixture.img"
name = "pin" + uuid.uuid4().hex[:8]
environment = dict(os.environ, GARDEN_PROFILE=str(profile))
def garden(root, *words):
    cmd = ["_build/garden", words[0], "-n", name, *words[1:]]
    output = subprocess.run(cmd, cwd=root, env=environment, capture_output=True, text=True, timeout=180)
    assert not output.returncode, output.stdout + output.stderr
    return output.stdout

def sha(path):
    return hashlib.sha256((base / "_build" / path).read_bytes()).hexdigest()

if not (profile / "root").exists():
    with disk.open("xb") as f:
        f.truncate(512 << 20)
    tree = profile / "system"
    shutil.copytree(base / "tests/fixtures" / fixture, tree, dirs_exist_ok=True)
    (tree / "std/text").mkdir(exist_ok=True, parents=True)
    shutil.copy(base / "src/std/text/inter.g", tree / "std/text")
    (tree / "platform.g").write_text(
        f'const BEDROCK str = "{sha("bedrock")}"\nconst SOURCE str = "{sha("apps/source.bin")}"\n')
    link = base / "_build" / (name + ".store.img")
    link.symlink_to(disk)
    try:
        garden(base, "boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
               "_build/apps/gateway.g.bin", "_build/apps/source.bin")
        try:
            garden(base, "src", "import", tree)
            root, code = re.findall("[0-9a-f]{64}", garden(base, "src", "hash", "main", "system.main"))
            report = garden(base, "stage", root)
            stage_marker = sha("apps/bootstrap.g.bin")
            assert code in report and stage_marker in report, report
            print(report, flush=True)
            (profile / "root").write_text(root)
        finally:
            garden(base, "halt")
    finally:
        link.unlink()

environment["GARDEN_BUILD_PORT"] = "0"
root = (profile / "root").read_text()
link = here / "_build" / (name + ".store.img")
link.symlink_to(disk)
try:
    log = garden(here, "boot", "console=1", "network=0", "buildport=0", "system=" + root)
    markers = (
        "offline: child 7", "bootstrap: G root ready", "cell 11: exit 0:")
    for marker in ("this is Bedrock " + sha("bedrock"), "the root " + root, *markers):
        assert marker in log, log
    assert no_compiler(log) and "source: the source graph" not in log, log
    visits = re.findall(r"offline: visit \d+", log)
    assert visits, log
    print(here, root, fixture, *visits, "pinned boot passed")
finally:
    link.unlink()
