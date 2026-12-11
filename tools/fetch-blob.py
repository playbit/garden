"""Fetch a pinned build input and atomically install it in the workspace."""
import fcntl
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory


def checksum(path):
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def fetch(url, expected, path, pass_fds=()):
    print(f"fetch {url}", flush=True)
    subprocess.run(["curl", "-fsSL", "--retry", "2", "--connect-timeout", "20",
                    "--max-time", "300", "-o", path, "--", url], check=True, pass_fds=pass_fds)
    actual = checksum(path)
    if actual != expected:
        sys.exit(f"{url}: SHA-256 {actual}, expected {expected}")


def cached_blob(cache, url, expected):
    directory = cache / expected
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    lock = os.open(directory, os.O_RDONLY)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX)
        blob = directory / "blob"
        if blob.is_file() and checksum(blob) == expected:
            print(f"blob cache hit {expected}", flush=True)
            return blob
        # curl inherits the lock so killing its parent cannot admit another
        # writer while curl is still writing or retrying the download.
        partial = directory / "download.part"
        partial.unlink(missing_ok=True)
        try:
            fetch(url, expected, partial, pass_fds=(lock,))
            partial.replace(blob)
        finally:
            partial.unlink(missing_ok=True)
        return blob
    finally:
        os.close(lock)


url, expected, target = sys.argv[1:]
expected = expected.lower()
if not re.fullmatch(r"[0-9a-f]{64}", expected):
    sys.exit("fetch-blob: expected a SHA-256 digest")
target = Path(target)
target.parent.mkdir(parents=True, exist_ok=True)
cache = os.environ.get("GARDEN_BLOB_CACHE")
if cache is None and os.environ.get("RUNNER_ENVIRONMENT") == "self-hosted":
    cache = Path.home() / "ci" / "blobs"
with TemporaryDirectory(dir=target.parent) as staging:
    output = Path(staging) / "blob"
    if cache and url.startswith(("https://blob.playbit.app/", "https://blob.garden/")):
        blob = cached_blob(Path(cache), url, expected)
        if sys.platform == "darwin":
            # APFS clones share blocks but workspace edits cannot change the cache.
            subprocess.run(["/bin/cp", "-c", blob, output], check=True)
        else:
            shutil.copyfile(blob, output)
    else:
        fetch(url, expected, output)
    output.replace(target)
