"""What a verified installation can start with and without its compiler, and under another key.

Run after gmake. Every story has its own disk and copy of the image. Name stories to run those alone.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import fcntl
import os
import re
import runpy
import shutil
import subprocess
import sys
import tempfile

import source
from source import BUILD, ROOT

sys.path.insert(0, str(ROOT / "tests"))
from desktop.recovery import wait

RUNTIME = runpy.run_path(str(ROOT / "tests/source-runtime.py"))
HASH = RUNTIME["HASH"]
APP = "probe.main"
PROBE = 'fn main = print "probe {}\\n"\n'
BOOT = ("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
        "_build/apps/gateway.g.bin", "_build/apps/source.bin")
MANIFEST = 260  # struct sys_manifest (cell/sys.h), whose last word is its flags


def pack(build, *, compiler=True, edit=None):
    """The installed image, one of an installation that omits its compiler, or one with an edited manifest."""
    grants = (BUILD / "build-grants").read_bytes()
    assert len(grants) == MANIFEST and grants[-4:] == b"\1\0\0\0"
    for name in ("init.bin", "source.bin"):
        shutil.copyfile(BUILD / "apps" / name, build / "apps" / name)
    if compiler and not edit:
        shutil.copyfile(BUILD / "initramfs.cpio", build / "initramfs.cpio")
    else:
        # The digest stays, so both images authenticate the same builds.
        (build / "grants").write_bytes(edit(grants) if edit else grants[:-4] + bytes(4))
        rows = (BUILD / "initramfs.list").read_text().splitlines(True)
        kept = [row.replace(str(row.split()[2]), str(build / "grants")) if row.split()[1] == "/build-grants" else row
                for row in rows if compiler or row.split()[1] != "/compiler"]
        assert len(kept) == len(rows) - (not compiler)
        listing = build / "image.list"
        listing.write_text("".join(kept))
        with (build / "initramfs.cpio").open("wb") as out:
            subprocess.run([BUILD / "linux/gen_init_cpio", listing], check=True, stdout=out)
    source.sign(build)
    return (build / "initramfs.cpio").stat().st_size


class Installation:
    """One disk and key. Each boot starts its console over."""

    def __init__(self, build, profile, console, garden):
        self.build, self.profile, self.console, self.garden = build, profile, console, garden

    def boot(self):
        self.garden(*BOOT)

    def start(self, code, label, jobs, ok=True):
        """Start a program by its code hash and count the compilers that ran for it."""
        at = self.console.stat().st_size
        said = self.garden("start", "-w", "100", code, label, ok=ok)
        log = self.console.read_bytes()[at:]
        assert log.count(b"native: build ") == jobs, log[-1500:]
        return said

    def probe(self, text):
        """Import the source with a probe that prints this text. Return its code hash."""
        tree = self.profile / "src"
        if not tree.exists():
            shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
        (tree / "probe.g").write_text(PROBE.format(text))
        self.garden("src", "import", tree)
        return re.findall(HASH, self.garden("src", "hash", "main", APP))[1]

    def seed(self):
        """Import the source, build one probe and leave another unbuilt."""
        codes = []
        for text in ("kept", "missing"):
            codes.append(self.probe(text))
            if text == "kept":
                assert "exited with 0" in self.start(codes[0], "kept", 1)
                self.garden("pin", "kept", codes[0])
        return codes

    def built_elsewhere(self):
        """The bytes of the last probe from a compiler outside this installation."""
        out = self.profile / "out"
        subprocess.run([sys.executable, "tools/native-build.py", "--jobs", "1", "--tree", self.profile / "src",
                        "--out", out, APP], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
        return next(out.rglob("*.bin"))


def omitted(at):
    """Without a compiler kept builds start, and a missing one is refused by name."""
    full = pack(at.build, compiler=True)
    at.boot()
    kept, missing = at.seed()
    at.garden("halt")
    print("image bytes", full, "without the compiler", pack(at.build, compiler=False), flush=True)
    for label in ("omitted", "again"):
        at.boot()
        assert "exited with 0" in at.start(kept, label, 0)
        assert "no compiler" in at.start(missing, "missing", 0, ok=False)
        assert "this installation has no compiler" in at.garden("src", "build", APP, ok=False)
        # Another machine's build of that program, however good, is no approval of it.
        at.garden("push", at.built_elsewhere())
        assert "no compiler" in at.start(missing, "missing", 0, ok=False)
        at.garden("collect")  # Its edges authenticate, so the pinned build stays.
        assert "exited with 0" in at.start(kept, label, 0)
        at.garden("halt")
    # The same disk under an image that has the compiler builds what was missing.
    pack(at.build, compiler=True)
    at.boot()
    assert "exited with 0" in at.start(kept, "back", 0)
    assert "exited with 0" in at.start(missing, "missing", 1)


def key(at):
    """A kept build is good only under the key that made it."""
    pack(at.build, compiler=True)
    at.boot()
    kept, _ = at.seed()
    at.garden("halt")
    saved = at.profile / "build-cache.key"
    original = saved.read_bytes()
    assert len(original) == 32 and original not in at.console.read_bytes()
    at.boot()
    at.start(kept, "same", 0)
    at.garden("halt")
    saved.write_bytes(os.urandom(32))
    at.boot()
    at.start(kept, "other", 1)
    at.garden("halt")


def short_key(at):
    """A damaged key is refused by the runner, never replaced."""
    pack(at.build, compiler=True)
    at.boot()
    kept, _ = at.seed()
    at.garden("halt")
    saved = at.profile / "build-cache.key"
    original = saved.read_bytes()
    saved.write_bytes(original[:31])
    at.boot()
    assert b"not booted as a verified installation: " in at.console.read_bytes()
    assert "verified installation" in at.start(kept, "refused", 0, ok=False)
    assert saved.read_bytes() == original[:31]
    at.garden("halt")
    saved.write_bytes(original)
    at.boot()
    at.start(kept, "repaired", 0)


def unverified(at):
    """An image that the runner did not check gets neither the key nor a build."""
    pack(at.build, compiler=True)
    at.boot()
    kept, _ = at.seed()
    at.garden("halt")
    with (at.build / "initramfs.cpio").open("ab") as image:
        image.write(bytes(512))
    at.boot()
    assert b"image differs from runner manifest" in at.console.read_bytes()
    assert "verified installation" in at.start(kept, "refused", 0, ok=False)
    assert "builds need a verified installation" in at.garden("src", "build", APP, ok=False)


def refused(at):
    """Bedrock's own checks, in an image that the runner approves."""
    for name, first in (("init", 32), ("source", 64)):
        # Another digest than the binary's in this one place.
        pack(at.build, edit=lambda grants: grants[:first] + bytes(32) + grants[first + 32:])
        at.boot()
        log = at.console.read_bytes()
        assert (b"installation withheld: init differs from boot manifest" in log) == (name == "init"), log[-1500:]
        assert (b"init has the installation" in log) == (name == "source"), log[-1500:]
        withheld = b"init: builds withheld: source differs from the boot manifest"
        assert (withheld in log) == (name == "source"), log[-1500:]
        assert "the Source its image names" in at.garden("src", "build", APP, ok=False)
        if name == "source":
            said = at.start(at.probe("unbuilt"), "refused", 0, ok=False)
            assert "its Source is not the one its image names" in said, said
        at.garden("halt")
    pack(at.build, edit=lambda grants: bytes(32) + grants[32:])
    at.garden(*BOOT, ok=False)
    assert b"boot: Bedrock differs from boot manifest" in at.console.read_bytes()
    # Flags that this Bedrock does not know, and a word that only the runner adds.
    pack(at.build, edit=lambda grants: grants[:-4] + b"\3\0\0\0")
    at.garden(*BOOT, ok=False)
    assert b"boot: cannot read boot manifest" in at.console.read_bytes()
    pack(at.build)
    for word in ("cachekey=new", "cachekey=saved", '"cachekey=new"', "packaged=" + "0" * 64):
        at.garden("boot", word, *BOOT[1:], ok=False)
        said = word.strip('"').partition("=")[0] + "= is the runner's own word"
        assert said.encode() in at.console.read_bytes(), word
    at.boot()
    assert b"init has the installation and its compiler" in at.console.read_bytes()


def by_itself(at):
    """Make the test's bundle one that boots by itself. Return the file that makes it so."""
    resources = at.build / "Garden.app/Contents/Resources"
    shutil.copyfile(at.build / "linux/Image", resources / "Image")
    shutil.copyfile(at.build / "initramfs.cpio", resources / "initramfs.cpio")
    shutil.copyfile(resources / "disk.version", at.profile / "disk.version")
    starter = resources / "disk.tar.xz"  # empty, since the profile has its disk
    starter.touch()
    return starter


def secret(at):
    """Garden.app asks the Keychain for the device secret only in a start with the installation's key."""
    pack(at.build, compiler=True)
    (at.build / "Garden.app/Contents/Resources/disk.version").write_text("0" * 64 + "\n")
    source.sign(at.build)
    by_itself(at)
    runner = at.build / "Garden.app/Contents/MacOS/GardenVM"
    key, console = at.profile / "build-cache.key", at.profile / "garden.console"

    def said():
        return console.read_text(errors="replace") if console.exists() else ""

    # This bundle has no Keychain entitlement, so asking is refused before the Keychain is reached.
    asked, withheld = "Garden device secret unavailable (-34018", "Garden device secret withheld (no installation key)"

    def start(says, **env):
        # A preparation over the access point offers the secret and opens no window.
        # Its parent holds the profile, as garden boot does. The guest isn't waited for.
        console.unlink(missing_ok=True)
        with open(at.profile / "garden.boot.lock", "w") as lock:
            fcntl.lockf(lock, fcntl.LOCK_EX)
            vm = subprocess.Popen([runner, "--prepare-source", "ap"], stdin=subprocess.DEVNULL,
                                  env=dict(os.environ, GARDEN_PROFILE=str(at.profile), GARDEN_BOOT_PARENT=str(os.getpid()), **env))
            try:
                wait(lambda: vm.poll() is not None or "Garden device secret" in said(), "the device secret's line", 60)
                vm.terminate()  # so that it removes its copy of the image
                vm.wait(30)
            finally:
                vm.kill()
                vm.wait()
        assert says in said() and (asked in said()) != (withheld in said()), said()[-1500:]

    start(asked)
    start(withheld, GARDEN_BUILD_PORT="0")
    start(asked)
    saved = key.read_bytes()
    key.write_bytes(saved[:31])
    start(withheld)
    # Without a file the next start makes a new key.
    key.unlink()
    start(asked)
    assert len(key.read_bytes()) == 32 and key.read_bytes() != saved
    # A disk kept elsewhere gets a key for this boot alone, under which nothing planted is approved.
    disk = at.profile / "disk.img"
    disk.rename(at.profile / "moved.img")
    disk.symlink_to(at.profile / "moved.img")
    start(asked)
    disk.unlink()
    (at.profile / "moved.img").rename(disk)


def packaged(at):
    """With a lasting key the one packaged root that runs is the one that the runner's own bundle ships."""
    pack(at.build, compiler=True)
    version = at.build / "Garden.app/Contents/Resources/disk.version"
    refusal = "is refused: it is not the packaged root that this Garden.app ships"
    init = at.build / "apps/init.bin"
    changed = at.build / "apps/changed.bin"
    changed.write_bytes(init.read_bytes() + bytes(1))

    def ship(root):
        version.write_text(root + "\n")
        source.sign(at.build)

    def stage(*roles, init=init):
        said = at.garden("stage", f"bedrock={BUILD / 'bedrock'}", f"init={init}",
                         *(f"{role}={at.build / 'apps' / name}" for role, name in roles))
        return re.search(f"staged the root ({HASH})", said)[1]

    def boot(*words, ok=True):
        at.garden("boot", *words, "offscreen=1", "service=0", "network=0", ok=ok)
        return at.console.read_text(errors="replace")

    def runs(log, root, slot, key=True, good=False):
        assert f"the root {root} in slot {slot}" in log, log[-1500:]
        assert ("init has the installation" in log) == key, log[-1500:]
        assert f"{slot}: root {root}" in at.garden("roots")
        if good:
            at.garden("good")
        at.garden("halt")

    # Without the key a boot is a development one, and any packaged root runs.
    at.garden("boot", "buildport=0", *BOOT[1:])
    gateway, builder = ("gateway", "gateway.g.bin"), ("source", "source.bin")
    shipped = stage(gateway, builder)
    at.garden("activate", shipped)
    at.garden("halt")

    # This bundle ships no disk, as a checkout's does not.
    log = boot(ok=False)
    assert f"slot current {refusal}" in log and "no root in current to boot, powering off" in log, log[-1500:]
    ship(shipped)
    runs(boot(), shipped, "current")

    # Another first cell or another line goes to the disk, and nothing of it runs.
    for others in (lambda: stage(gateway, builder, init=changed), lambda: stage(gateway)):
        boot()
        other = others()
        assert other != shipped
        at.garden("activate", other, ok=False)
        log = at.console.read_text(errors="replace")
        assert f"slot current {refusal}" in log and f"the root {other} in slot" not in log, log[-1500:]
        at.garden("halt")
    runs(boot(), shipped, "good")
    log = boot("system=" + other, ok=False)
    assert "system=: names a packaged root that is refused" in log and "no slot holds" not in log, log[-1500:]
    runs(boot("system=" + shipped), shipped, "good")

    # Without the key it runs as before and can become good. Then neither slot may boot with it.
    runs(boot("buildport=0"), other, "current", key=False, good=True)
    log = boot(ok=False)
    assert f"slot good {refusal}" in log and "no root in current to boot, powering off" in log, log[-1500:]

    # Garden.app by itself names its root without the key too.
    starter = by_itself(at)
    alone = subprocess.run([at.build / "Garden.app/Contents/MacOS/garden", "boot", "network=0", other], capture_output=True, text=True,
                           env=dict(os.environ, GARDEN_PROFILE=str(at.profile)), stdin=subprocess.DEVNULL, timeout=60)
    starter.unlink()
    log = alone.stdout + alone.stderr
    assert alone.returncode and refusal in log and "init has the installation" not in log, log[-1500:]
    # A refused root isn't a missing one, which garden would prepare in another boot first.
    assert "could not boot the selected root" in log, log[-1500:]
    ship(other)
    runs(boot(), other, "current")


STORIES = {story.__name__: story for story in (omitted, key, short_key, unverified, refused, packaged, secret)}


def run(name):
    with source.private_build() as build, tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        profile = Path(tmp).resolve()
        with RUNTIME["instance"](profile, build) as (_, console, garden):
            STORIES[name](Installation(build, profile, console, garden))
    print(name, "ok", flush=True)


def main():
    if set(sys.argv[1:]) - STORIES.keys():
        sys.exit("usage: installation.py [" + "|".join(STORIES) + "]...")
    with ThreadPoolExecutor(2) as pool:
        for result in [pool.submit(run, name) for name in sys.argv[1:] or STORIES]:
            result.result()


if __name__ == "__main__":
    main()
