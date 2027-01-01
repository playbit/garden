#!/usr/bin/env python3
"""Exercise both desktop banks against one disposable, compiler-enabled Pi profile."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, "host/pi5")
import shared
import upgrade


def refused(profile, image, reason):
    before = upgrade.digest(profile / "disk.img")
    try:
        with upgrade.machine(profile, installed=True, desktop=image):
            raise AssertionError("unexpected boot")
    except SystemExit:
        assert reason in (profile / "console").read_text(errors="replace"), reason
    assert before == upgrade.digest(profile / "disk.img")


def wrong_owner(profile, image):
    disk = profile / "disk.img"
    before = upgrade.digest(disk)
    for first, reason in (("", "requires an owner"), (" first=1", "requires the verified first cell")):
        line = (f"console=hvc0 share=garden desktop={image} source=0{first} -- "
                "/garden/_build/apps/source.bin /garden/_build/tests/hello.bin")
        run = subprocess.run(["_build/vzrun", "_build/linux/Image", "_build/initramfs.cpio", line,
                              "2048", "4", f"share={Path.cwd()}", f"disk={disk}",
                              f"agent={profile}/agent.sock"], env=dict(os.environ, GARDEN_PROFILE=str(profile),
                              GARDEN_BUILD_PORT="1"), stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             text=True, timeout=45)
        assert reason in run.stdout and "hello from cell" not in run.stdout, run.stdout[-800:]
        assert before == upgrade.digest(disk)


def exercise(profile):
    with (profile / "disk.img").open("xb") as f:
        f.truncate(1 << 30)
    key = os.urandom(32)
    (profile / "build-cache.key").write_bytes(key)
    tree = profile / "src"
    shutil.copytree("src", tree, ignore=shutil.ignore_patterns(".base", ".git"))
    with upgrade.machine(profile) as (garden, _):
        garden("src", "import", tree)
        garden("src", "merge", "upstream", (tree / ".base").read_text().strip())
        garden("src", "abort", "mirror")
        root = garden("src", "hash", "main", "sys.garden.main").split()[0]
    initial = shared.confirm(profile, None, root)
    a, b = "a" * 64, "b" * 64
    shared.prepare(profile, [a, b])
    wrong_owner(profile, a)
    refused(profile, "c" * 64, "unknown shared desktop")
    refused(profile, None, "no superblock verifies")
    disk = profile / "disk.img"
    with disk.open("r+b") as f:
        saved = f.read(136)
        f.seek(104)
        f.write(bytes(32))
    refused(profile, a, "incompatible shared desktop header")
    # Both identities and the checksum are valid, but this header belongs
    # to a compiler-free installation with the same compiler digest.
    grants = (upgrade.build / "build-grants").read_bytes()
    assert grants[-4:] == (1).to_bytes(4, "little")
    assert saved == shared.header(grants, [a, b])[:136]
    with disk.open("r+b") as f:
        f.write(shared.header(grants[:-4] + bytes(4), [a, b])[:136])
    for image in (a, b):
        refused(profile, image, "incompatible shared desktop header")
    with disk.open("r+b") as f:
        f.write(saved)

    with upgrade.machine(profile, installed=True, desktop=b) as (garden, _):
        garden("src", "open", "main", "personal")
        garden("src", "put", "personal", "sys.home.frame", stdin="const BAR int = 35\n")
        garden("src", "commit", "personal", "Edit under B")
        edited = garden("src", "hash", "main", "sys.garden.main").split()[0]
        assert edited != root
        garden("src", "open", "main", "scratch")
        garden("src", "put", "scratch", "studio", stdin="fn idea -> int = 42\n")
    with upgrade.machine(profile, desktop=b) as (garden, _):
        garden("stage", edited)
    # Stop after stage, before activation. A must not even see B's trial.
    with upgrade.machine(profile, installed=True, desktop=a) as (garden, _):
        assert upgrade.selection(garden("roots"), root, True) == initial
        assert edited not in garden("roots")
        assert "42" in garden("src", "show", "scratch", "studio.idea")
        garden("collect")
    with upgrade.machine(profile, installed=True, desktop=b) as (garden, _):
        assert "trial: root " + edited in garden("roots")
    second = shared.confirm(profile, b, edited)
    # Only B's slots name its edited Home and the frame that Home starts.
    # Save that frame from A, release it and collect. B's own entry must
    # survive, as the boots of B below show.
    with upgrade.machine(profile, installed=True, desktop=a) as (garden, _):
        garden("start", garden("src", "hash", "main", "sys.home.frame.main").split()[1], "mine", "client")
        assert "pin app/mine: " in garden("binaries")
        garden("unpin", "app/mine")
        garden("collect")
    for image, expected in ((a, initial), (b, second), (a, initial)):
        with upgrade.machine(profile, installed=True, desktop=image) as (garden, _):
            assert upgrade.selection(garden("roots"), expected["root"], True) == expected
            assert garden("src", "hash", "main", "sys.garden.main").split()[0] == edited
            assert "35" in garden("src", "show", "main", "sys.home.frame.BAR")
            assert "42" in garden("src", "show", "scratch", "studio.idea")
            garden("collect")
    assert (profile / "build-cache.key").read_bytes() == key


if __name__ == "__main__":
    os.umask(0o077)
    with tempfile.TemporaryDirectory() as tmp:
        profile = Path(tmp).resolve()
        assert not profile.is_relative_to(Path.cwd())
        try:
            exercise(profile)
        except BaseException:
            print((profile / "console").read_text(errors="replace")[-1200:])
            raise
    print("Shared desktop selections, edits, drafts and collection passed")
