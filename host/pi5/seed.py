"""Seed a new Pi store. Only an installed desktop boots from its own source."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import uuid


def seed(directory, installed):
    os.umask(0o077)
    build = Path("_build")
    name = "piseed" + uuid.uuid4().hex[:10]
    disk = build / (name + ".store.img")
    env = dict(os.environ, GARDEN_PROFILE=str(directory))

    def garden(command, *args):
        return subprocess.check_output([build / "garden", command, "-n", name, *args],
                                       env=env, text=True, timeout=600).strip()

    # Use a fresh disk, never a copy of a person's profile. Import also
    # writes mirror metadata, so give it a private copy of the source.
    tree = directory / "src"
    shutil.copytree("src", tree, ignore=shutil.ignore_patterns(".base", ".git"))
    image = directory / "disk.img" if installed else disk
    with image.open("xb") as f:
        f.truncate(256 * 1024 * 1024)
    if installed:
        disk.symlink_to(image)
    try:
        # Checking all of sys.garden.main and its children outgrows
        # Source's share of the default 2 GiB bootstrap.
        memory = ["mem=4096"] if installed else []
        garden("boot", *memory, "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
               "_build/apps/gateway.g.bin", "_build/apps/source.bin")
        try:
            garden("src", "import", tree)
            if installed:
                revision = (tree / ".base").read_text().strip()
                garden("src", "merge", "upstream", revision)
                garden("src", "abort", "mirror")
                root = garden("src", "hash", revision, "sys.garden.main").split()[0]
                print("Installing sys.garden.main", root, flush=True)
                print(garden("stage", root), flush=True)
                print(garden("activate", root), flush=True)
                deadline = time.monotonic() + 90
                while time.monotonic() < deadline:
                    if "current copied to good" in (build / (name + ".console")).read_text(errors="replace"):
                        break
                    time.sleep(0.2)
                else:
                    raise RuntimeError(f"{name} did not confirm its desktop")
            else:
                print(garden("src", "hash", "main", "sys.home.main"))
        finally:
            garden("halt")
        if installed:
            key = directory / "build-cache.key"
            if key.stat().st_mode & 0o077 or key.stat().st_size != 32:
                raise RuntimeError("expected a private installation key")
        else:
            image.replace(build / "pi-gpu/initial.store")
    finally:
        disk.unlink(missing_ok=True)


if __name__ == "__main__":
    if len(sys.argv) == 2:
        profile = Path(sys.argv[1]).resolve()
        if profile.is_relative_to(Path.cwd()) or profile.stat().st_mode & 0o077:
            raise RuntimeError("expected a private temporary profile outside the checkout")
        # Source and its compiler are identical on Mac and Pi. Check the
        # image that will consume this profile, including a debug build.
        images = Path("_build/linux-pi5")
        if not any("store=/sd/garden-dev/store" in cmd.read_text().split()
                   for cmd in (images / "boot/garden.txt", images / "debug/boot/garden.txt")
                   if cmd.is_file()):
            raise RuntimeError("build pi5-kms PI5_STORE=installed first")
        seed(profile, True)
    else:
        with tempfile.TemporaryDirectory() as tmp:
            seed(Path(tmp).resolve(), False)
