"""Import the checked-out G sources into a new, disposable Pi store."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import uuid


def seed(directory):
    build = Path("_build")
    name = "piseed" + uuid.uuid4().hex[:10]
    disk = build / (name + ".store.img")
    env = dict(os.environ, GARDEN_PROFILE=str(directory))

    def garden(command, *args):
        subprocess.run([build / "garden", command, "-n", name, *args],
                       env=env, check=True, timeout=180)

    # Use a fresh disk, never a copy of a person's profile. Import also
    # writes mirror metadata, so give it a private copy of the source.
    tree = directory / "src"
    shutil.copytree("src", tree, ignore=shutil.ignore_patterns(".base", ".git"))
    with disk.open("xb") as f:
        f.truncate(256 * 1024 * 1024)
    try:
        garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
               "_build/apps/gateway.g.bin", "_build/apps/source.bin")
        try:
            garden("src", "import", tree)
            garden("src", "hash", "main", "sys.home.main")
        finally:
            garden("halt")
        disk.replace(build / "pi-gpu/initial.store")
    finally:
        disk.unlink(missing_ok=True)


with tempfile.TemporaryDirectory(dir="_build/pi-gpu") as tmp:
    seed(Path(tmp).resolve())
