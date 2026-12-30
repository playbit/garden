#!/usr/bin/env python3
"""Exercise the real dev launcher without touching either development instance."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

from compiler_checks import app_jobs

ROOT = Path(__file__).resolve().parents[1]


def exercise(tmp):
    # The CLI locates the checkout relative to its app bundle. Keep even
    # the instance links, sockets and agent state private to this run.
    repo = tmp / "garden"
    build = repo / "_build"
    (build / "linux").mkdir(parents=True)
    (repo / "host/macos").mkdir(parents=True)
    for path in ("run.sh", "host/macos/dev.sh", "_build/bedrock", "_build/linux/Image", "_build/initramfs.cpio"):
        shutil.copy2(ROOT / path, repo / path)
    for path in ("src", "_build/apps", "_build/Garden.app"):
        shutil.copytree(ROOT / path, repo / path, symlinks=True)
    (build / "garden").symlink_to("Garden.app/Contents/MacOS/garden")
    profile = tmp / "test profile"
    profile.mkdir()
    env = dict(os.environ, GARDEN_PROFILE=str(profile), GARDEN_AGENT_HARNESS=str(tmp / "absent"))
    disk = profile / "disk.img"
    key = profile / "build-cache.key"
    link = build / "dev-installed.store.img"
    pid = build / "dev-installed.pid"

    def run(*args, ok=True, text=None):
        result = subprocess.run(args, cwd=repo, env=env, input=text, text=True, capture_output=True, timeout=600)
        assert (result.returncode == 0) == ok, (args, result.stdout, result.stderr)
        return result.stdout.strip() if ok else result.stderr

    def launch(*args, ok=True):
        return run("./run.sh", "dev", "installed", *args, "offscreen=1", ok=ok)

    def desktop():
        fresh = not disk.exists()
        start = time.monotonic()
        launch()
        ready = time.monotonic()
        while '"Your first drawing"' not in garden("tree"):
            assert time.monotonic() - ready < 30, "Personal did not finish opening"
            time.sleep(.05)
        personal = time.monotonic()
        log = (build / "dev-installed.console").read_text(errors="replace")
        jobs = app_jobs(log)
        if fresh:
            # The failed import above never reaches staging. Activation
            # keeps the installer console while the real boot has its own.
            staged = sum(app_jobs(p.read_text(errors="replace"))
                         for p in build.glob("install.*.console"))
            assert staged > 0
            print(f"first install with {staged} compiler jobs", flush=True)
        print(f"launch {ready - start:.3f}s, Personal {personal - start:.3f}s, {jobs} builds", flush=True)
        assert jobs == 0 and "/garden/_build/apps/home.g.bin.files," in log, log[-1500:]

    def garden(op, *args, **kwargs):
        return run("_build/garden", op, "-n", "dev-installed", *args, **kwargs)

    def halt():
        runner = int(pid.read_text())
        start = time.monotonic()
        garden("halt")
        assert not pid.exists()
        assert subprocess.run(["ps", "-p", str(runner)], capture_output=True).returncode == 1
        print(f"runner exited after {time.monotonic() - start:.2f}s", flush=True)

    original = os.urandom(32)
    key.touch(mode=0o600)
    key.write_bytes(original)
    inode = key.stat().st_ino
    entry = repo / "src/sys/garden.g"
    entry.rename(tmp / "entry")
    launch(ok=False)
    assert not disk.exists() and not link.is_symlink() and not list(profile.glob("install.*"))
    assert key.read_bytes() == original and key.stat().st_ino == inode
    (tmp / "entry").rename(entry)

    try:
        desktop()
        assert disk.samefile(link) and key.read_bytes() == original and key.stat().st_ino == inode
        roots = garden("roots")
        base = garden("src", "log", "main").split()[0]
        assert garden("src", "log", "upstream").split()[0] == base
        shipped = garden("src", "hash", "main", "sys.garden.main").split()[0]
        assert f"current: root {shipped}, attempts 0 (running)" in roots
        assert f"good: root {shipped}, attempts 0" in roots
        garden("src", "open", "main", "work")
        garden("src", "put", "work", "studio", text="fn idea -> int = 70\n")
        personal = garden("src", "commit", "work", "Personal source")
        garden("src", "put", "work", "studio", text="fn idea -> int = 71\n")
        draft = garden("src", "hash", "work")
        blob = garden("blob", "put", "-", text="iris")
        halt()

        link.unlink()
        key.rename(tmp / "saved")
        assert "build-cache.key" in launch(ok=False)
        assert not key.exists() and not pid.exists()
        key.write_bytes(os.urandom(32))
        key.chmod(0o600)
        assert "runner's manifest" in launch(ok=False)
        halt()
        (tmp / "saved").replace(key)

        # A visible Home without the installation key isn't a managed desktop.
        ramdisk = build / "initramfs.cpio"
        size = ramdisk.stat().st_size
        with ramdisk.open("ab") as f:
            f.write(bytes(512))  # valid cpio padding, mismatched runner manifest
        assert "runner's manifest" in launch(ok=False)
        assert "image differs from runner manifest" in (build / "dev-installed.console").read_text(errors="replace")
        halt()
        # Restore this runner’s image even if another test rebuilt the checkout.
        with ramdisk.open("r+b") as f:
            f.truncate(size)
        (repo / "src").rename(tmp / "source")
        (build / "apps").rename(tmp / "apps")
        desktop()
        assert garden("roots") == roots
        halt()
        (tmp / "apps").rename(build / "apps")
        for options in (("checkout",), ()):
            launch(*options)
            assert garden("src", "log", "main").split()[0] == personal
            assert garden("src", "hash", "work") == draft
            assert garden("blob", "read", blob) == "iris"
            if not options:
                assert garden("roots") == roots
            halt()
    finally:
        if pid.exists():
            garden("halt")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir="/private/tmp") as directory:
        exercise(Path(directory))
