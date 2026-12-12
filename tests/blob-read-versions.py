#!/usr/bin/env python3
"""Read the same packaged root and disk with its original runner and the current runner."""
import argparse
from contextlib import ExitStack
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import uuid

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from blobid import base58, blob_id


def exercise(previous, tmp):
    current = ROOT / "_build"
    assert previous != current, "supply the older checkout's _build"
    name = "br" + uuid.uuid4().hex[:8]
    env = dict(os.environ, GARDEN_PROFILE=str(tmp))
    disk = tmp / "store.img"
    with disk.open("xb") as f:
        f.truncate(256 << 20)

    def garden(build, op, *args):
        return subprocess.check_output([build / "garden", op, "-n", name, *args],
                                       cwd=build.parent, env=env, timeout=90)

    boot = ["offscreen=1", "service=0", "network=0", "buildport=0"]
    gateway = previous / "apps/gateway.g.bin"
    if not gateway.is_file():
        gateway = previous / "apps/gateway.bin"
    blobs = {}
    with ExitStack() as cleanup:
        for build in [previous, current]:
            link = build / (name + ".store.img")
            link.symlink_to(disk)
            cleanup.callback(link.unlink)
            cleanup.callback(subprocess.run, [build / "garden", "halt", "-n", name],
                             cwd=build.parent, env=env, capture_output=True, timeout=60)
        garden(previous, "boot", *boot, "gateway=0", "source=1", "fs=2",
               gateway, "_build/apps/source.bin", "_build/apps/fs.g.bin")
        payload = tmp / "payload"
        for data in [bytes(range(39)), b"a" * (2 << 20) + bytes(range(17))]:
            payload.write_bytes(data)
            blob = garden(previous, "blob", "put", payload).decode().strip()
            assert blob == base58(blob_id(data)), blob
            blobs[blob] = data
        staged = garden(previous, "stage", "sv=_build/sv", "init=_build/apps/init.bin",
                        f"gateway={gateway}", "source=_build/apps/source.bin",
                        "fs=_build/apps/fs.g.bin").decode()
        root = re.search(r"staged the root ([0-9a-f]{64})", staged)[1]
        garden(previous, "halt")

        for build in [previous, current]:
            garden(build, "boot", *boot, "system=" + root)
            assert any(root in line and "(booted from it)" in line
                       for line in garden(build, "roots").decode().splitlines())
            calls = []
            for i, (blob, data) in enumerate(blobs.items(), start=1):
                assert garden(build, "blob", "read", blob) == data, blob
                target = tmp / f"export-{i}"
                target.unlink(missing_ok=True)
                args = dict(instance=name, operation="read", id=blob, path=str(target))
                calls.append(dict(jsonrpc="2.0", id=i, method="tools/call",
                                  params=dict(name="garden_blob", arguments=args)))
            responses = subprocess.check_output([build / "garden", "mcp"], cwd=build.parent,
                env=env, text=True, input="".join(json.dumps(q) + "\n" for q in calls), timeout=90)
            results = {r["id"]: r["result"] for line in responses.splitlines()
                       if "id" in (r := json.loads(line))}
            for q in calls:
                args = q["params"]["arguments"]
                data = blobs[args["id"]]
                assert results[q["id"]].get("structuredContent") == {"bytes": len(data)}, results
                assert Path(args["path"]).read_bytes() == data
            garden(build, "halt")
            print(f"{build}/garden read 39 and 2097169 bytes via CLI and MCP on root {root}",
                  flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("packaged_build", type=Path, help="the previous version's _build")
    previous = parser.parse_args().packaged_build.resolve()
    with tempfile.TemporaryDirectory() as tmp:
        exercise(previous, Path(tmp))
