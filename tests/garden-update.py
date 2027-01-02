#!/usr/bin/env python3
"""One profile goes from an older packaged Garden.app to a newer one and back
with the person's work, and a version that fails leaves the disk as it was.

    tests/garden-update.py <old Garden.app> <new Garden.app>

Both are made by host/macos/package.sh, of two checkouts. Everything runs on
disposable profiles, without a window or a network."""
from importlib import import_module
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time

project = import_module("home-project")
agents = import_module("home-agents")
HOST = {k: v for k, v in os.environ.items() if not k.startswith("GARDEN")}


def version(app):
    return (app / "Contents/Resources/disk.version").read_text().strip()


def start(app, profile):
    return subprocess.Popen([app / "Contents/MacOS/GardenVM", "--update"], env=dict(HOST, GARDEN_PROFILE=str(profile)))


def said(profile):
    return (profile / "garden.console").read_text(errors="replace").replace("\r", "")


def update(app, profile, refused=None):
    """Bring the profile to this app, or see it refused with the disk as it was."""
    before, began = refused and state(profile), time.monotonic()
    status = start(app, profile).wait(600)
    assert not list(profile.glob("update.[0-9]*")), list(profile.iterdir())
    if refused is None:
        assert status == 0, said(profile)[-3000:]
        assert version(app) == (profile / "disk.version").read_text().strip()
        print(f"  {version(app)[:12]} in {time.monotonic() - began:.1f} s", flush=True)
        return
    assert status == 1 and refused in said(profile), (status, said(profile)[-3000:])
    assert state(profile) == before, "the refused update changed the disk"
    print("  refused:", next(l for l in said(profile).splitlines() if refused in l)[:200], flush=True)


def state(profile):
    """What a refused update must not change: the disk file, unwritten, its version and the build key."""
    disk = (profile / "disk.img").stat()
    return (disk.st_ino, disk.st_mtime_ns, disk.st_blocks, (profile / "disk.version").read_bytes(),
            (profile / "build-cache.key").read_bytes())


def copy(profile, to):
    shutil.rmtree(to, ignore_errors=True)
    to.mkdir()
    for name in ("disk.img", "disk.version", "build-cache.key"):
        subprocess.run(["/bin/cp", "-cp", profile / name, to / name], check=True)
    return to


def changed(app, to, home=None, root=None):
    """The app with another program for its Home. What it ships then names another root."""
    subprocess.run(["/bin/cp", "-cRp", app, to], check=True)
    if home:
        shutil.copyfile(home, to / "Contents/Resources/bootstrap/apps/drawings.g.bin")
    if root:
        (to / "Contents/Resources/disk.version").write_text(root + "\n")
    return to


class Person(project.Desktop):
    def use(self, app):
        self.package = app / "Contents"

    def quit(self):
        assert ": fault" not in self.log(), self.log()[-3000:]
        self.halt()

    def roots(self, app):
        """This app's root is the one that runs, and the one to fall back to."""
        slots = self("roots")
        for slot in ("current", "good"):
            assert re.search(rf"^{slot}: [^\n]*{version(app)}", slots, re.M), slots

    def talked(self):
        self.outline("File Systems", "Weather", "Evening")
        self.click("Conversation")
        self.see('"Ask about the rain"')

    def decided(self, text):
        """What finish left: Main as reviewed, the setting and the conversation."""
        self.boot()
        self.talked()
        self.run("Main", text)
        self.outline("Settings", "Date & Time")
        self.see(r'"UTC\+01:00"')
        assert "kept" in self("src", "show", "main", "mine.motto")


def there_and_back(d, old, new):
    d.install(old)
    (d.profile / "disk.version").write_text(version(old) + "\n")
    print("Work in the older app", flush=True)
    project.begin(d)
    d.outline("Evening")
    agents.write(d, "Ask about the rain")
    d("src", "open", "main", "mine")
    subprocess.run([project.BUILD / "garden", "src", "-n", d.name, "put", "mine", "mine"], check=True, text=True,
                   input='fn motto -> str = "kept"\n', cwd=project.ROOT, stdout=subprocess.DEVNULL)
    d("src", "commit", "mine", "My program")
    d.quit()
    key, place = (d.profile / "build-cache.key").read_bytes(), d.profile.stat().st_ino

    print("Update, and finish that review in the newer app", flush=True)
    update(new, d.profile)
    d.use(new)
    project.finish(d)
    d.talked()
    d.roots(new)
    d.quit()

    print("Return with the newer work, and go on there", flush=True)
    update(old, d.profile)
    d.use(old)
    d.decided("Good evening")
    d.roots(old)
    d.outline("Main")
    d.click("app.g")
    d.click("Open")
    d.replace('fn greeting -> str = "Good evening"', "evening", "night")
    d.run("Main", "Good night")
    d.quit()

    print("Update again with what the older app added", flush=True)
    update(new, d.profile)
    d.use(new)
    d.decided("Good night")
    d.quit()
    assert (d.profile / "build-cache.key").read_bytes() == key and d.profile.stat().st_ino == place


def cut_short(d, old, new, tmp):
    print("Killed at any moment, the older app still has its disk", flush=True)
    update(old, d.profile)
    at = copy(d.profile, tmp / "cut")
    began = time.monotonic()
    update(new, copy(d.profile, tmp / "whole"))
    took, was, kills, desktop = time.monotonic() - began, state(at), 0, 0
    for tenth in range(10):
        app = start(new, at)
        time.sleep(.05 + took * tenth / 10)
        if app.poll() is not None:
            at = copy(d.profile, at) # faster than the one that was timed
            break
        app.kill()
        app.wait()
        kills += 1
        left = at / "disk.version"
        if not left.exists() or left.read_text().strip() == version(new):
            # Faster than the one that was timed: this kill came in the exchange or after it.
            assert not left.exists() or (at / "disk.img").stat().st_ino != was[0], "the new version beside the old disk"
            break
        assert state(at) == was, f"killed after {tenth} tenths: the disk changed"
        for console in at.glob("update.[0-9]*/garden.console"):
            desktop += "is Home: the Display" in console.read_text(errors="replace")
    assert desktop, "no kill came during the second start, the desktop's"
    # The two moments inside the exchange, which a kill cannot aim at: the old
    # disk with no version, and the new one.
    update(new, at)
    (at / "disk.version").unlink()
    update(new, at)
    (at / "disk.version").unlink()
    update(old, at)
    print(f"  {kills} kills, {desktop} of the desktop, and both moments of the exchange", flush=True)


def refused(d, old, new, tmp):
    print("A version that fails is refused", flush=True)
    at = copy(d.profile, tmp / "refused")
    missing = changed(new, tmp / "missing.app")
    (missing / "Contents/Resources/bootstrap/apps/vault.g.bin").unlink()
    update(missing, at, refused="vault.g.bin")
    # A Home that ends at once. The app names the root it makes only when told
    # which, and the first refusal says it.
    ends = changed(new, tmp / "ends.app", home=project.BUILD / "tests/hello.bin")
    update(ends, at, refused="the root made here is ")
    root = said(at).split("the root made here is ")[1][:64]
    update(changed(ends, tmp / "named.app", root=root), at, refused="Home or another part of the system ended")
    d2 = Person(at, d.shots)
    try:
        d2.use(old)
        d2.decided("Good night")
        d2.quit()
    finally:
        end(d2)


def end(d):
    d("halt", ok=False)
    if d.vm:
        d.vm.kill()
        d.vm.wait()
    d.link.unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("old", type=Path)
    parser.add_argument("new", type=Path)
    parser.add_argument("--out", type=Path, help="keep screenshots here")
    args = parser.parse_args()
    old, new = args.old.resolve(), args.new.resolve()
    assert version(old) != version(new), "both apps ship one root: there is nothing to update"
    if args.out:
        args.out.mkdir(parents=True, exist_ok=True)
    # Short names: a socket's path in the copy's directory has 104 bytes.
    with tempfile.TemporaryDirectory(prefix="gu-") as tmp:
        tmp = Path(tmp).resolve()
        (tmp / "p").mkdir()
        d = Person(tmp / "p", args.out and args.out.resolve())
        try:
            there_and_back(d, old, new)
            cut_short(d, old, new, tmp)
            refused(d, old, new, tmp)
        finally:
            end(d)
    print("PASS", flush=True)
