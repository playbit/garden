"""Two workspaces share one verified download, including after a failed fetch."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

helper = Path(__file__).resolve().parents[1] / "tools" / "fetch-blob.py"
url = "https://blob.playbit.app/example"

with TemporaryDirectory() as directory:
    root = Path(directory)
    source = root / "source"
    source.write_bytes(b"expected")
    digest = hashlib.sha256(source.read_bytes()).hexdigest()
    cache = root / "cache"
    env = dict(os.environ, GARDEN_BLOB_CACHE=str(cache), PATH=str(root) + ":" + os.environ["PATH"])
    curl = root / "curl"
    curl.write_text('''#!/bin/sh
set -eu
while [ "$1" != "-o" ]; do shift; done
echo fetch >> requests
sleep 0.2
cp source "$2"
''')
    curl.chmod(0o755)
    a, b = root / "a/blob", root / "b/blob"
    command = [sys.executable, helper, url, digest]
    jobs = [subprocess.Popen([sys.executable, helper, origin, pin, target], cwd=root, env=env,
                             stdout=subprocess.DEVNULL)
            for origin, pin, target in ((url, digest, a), ("https://blob.garden/example", digest.upper(), b))]
    for job in jobs:
        assert job.wait(timeout=15) == 0
    assert (root / "requests").read_text().splitlines() == ["fetch"]
    assert a.read_bytes() == b.read_bytes() == source.read_bytes()

    # A workspace edit cannot write into the cache. A corrupt cache entry
    # must be fetched again, and a bad replacement must not be installed.
    a.write_bytes(b"workspace edit")
    blob = cache / digest / "blob"
    assert blob.read_bytes() == source.read_bytes()
    blob.write_bytes(b"damaged cache")
    source.write_bytes(b"bad download")
    failed = subprocess.run([*command, b], cwd=root, env=env, capture_output=True, timeout=15)
    assert failed.returncode != 0 and b"SHA-256" in failed.stderr
    assert b.read_bytes() == b"expected"
    source.write_bytes(b"expected")
    subprocess.run([*command, b], cwd=root, env=env, check=True, stdout=subprocess.DEVNULL)
    assert blob.read_bytes() == b.read_bytes() == source.read_bytes()
    assert (root / "requests").read_text().splitlines() == ["fetch"] * 3
    print("fetch-blob: concurrent miss, private copies and checksum recovery passed")
