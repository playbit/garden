#!/usr/bin/env python3
"""One person takes a project from its first window to a published change on an
installed Garden, with a restart in the middle. Everything after the install
happens in Home, with keys and presses."""
from importlib import import_module
from concurrent.futures import ThreadPoolExecutor
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
import uuid

from desktop.recovery import press, select_window, wait

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
CODES = dict(import_module("home-views").CODES)
OPTIONS = ["offscreen=1", "service=0", "network=0"]
# The memory Garden.app gives its machine. It builds its desktop with it too.
MEMORY = "mem=2048"
BOX = r'glyph-run at [^\n]*? visible ([\d.]+),([\d.]+) ([\d.]+)x([\d.]+) color \w+ '


class Desktop:
    """A disk outside the guest's share, as an ordinary profile is. One inside
    it gets no lasting build key, and its desktop then starts no programs."""

    ENTRY = "sys.garden.main"
    env = {}  # more of a command's environment

    def __init__(self, profile, shots):
        self.profile, self.shots = profile, shots
        self.name = "p" + uuid.uuid4().hex[:5]
        self.console = BUILD / (self.name + ".console")
        self.link = BUILD / (self.name + ".store.img")
        self.link.symlink_to(profile / "disk.img")
        self.package = self.vm = None

    def __call__(self, op, *args, ok=True):
        r = subprocess.run([BUILD / "garden", op, "-n", self.name, *map(str, args)], cwd=ROOT, text=True,
                           env=dict(os.environ, GARDEN_PROFILE=str(self.profile), **self.env), capture_output=True, timeout=300)
        assert r.returncode == 0 or not ok, (op, args, r.stdout[-1500:], r.stderr[-1500:])
        return r.stdout.strip()

    def log(self):
        return self.console.read_text(errors="replace")

    def copy(self, tree):
        shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))

    def install(self, package):
        if package:
            self.package = package / "Contents"
            subprocess.run(["/usr/bin/tar", "-xJf", package / "Contents/Resources/disk.tar.xz", "-C", self.profile],
                           check=True)
            return
        self.copy(self.profile / "src")
        with (self.profile / "disk.img").open("xb") as f:
            f.truncate(1 << 30)
        self("boot", *OPTIONS, MEMORY, "gateway=0", "source=1", "_build/apps/gateway.g.bin", "_build/apps/source.bin")
        self("src", "import", self.profile / "src")
        base = (self.profile / "src/.base").read_text().strip()
        self("src", "merge", "upstream", base)
        self("src", "abort", "mirror", ok=False)
        root = self("src", "hash", base, self.ENTRY).split()[0]
        self("stage", root)
        self("activate", root)
        wait(lambda: "init: G root ready, current copied to good" in self.log(), "the installed desktop", 60)
        self.halt()

    def boot(self, *extra):
        if self.package:
            self.boot_package()
        else:
            self("boot", *OPTIONS, MEMORY, *extra)
        self.see('"New Drawing[.]{3}"')

    def boot_package(self):
        """Only the runner that ships a packaged root boots it on a disk with a lasting key."""
        files, at = self.package / "Resources", str(BUILD / self.name)
        with self.console.open("wb") as console:
            self.vm = subprocess.Popen(
                [self.package / "MacOS/GardenVM", files / "Image", files / "initramfs.cpio",
                 "console=hvc0 driver_async_probe=virtio-pci", MEMORY.partition("=")[2], "4",
                 f"disk={self.profile}/disk.img", f"pid={at}.pid", f"agent={at}.sock", "gpu=1"],
                env=dict(os.environ, GARDEN_PROFILE=str(self.profile)), stdin=subprocess.DEVNULL,
                stdout=console, stderr=console)
        wait(lambda: self.vm.poll() is not None or "pong" in self("ping", ok=False), "the packaged Garden", 60)
        assert self.vm.poll() is None, self.log()[-3000:]

    def halt(self):
        if self.vm:
            # garden halt waits for the process to go. It is this one's child, so reap it meanwhile.
            with ThreadPoolExecutor(1) as pool:
                ended = pool.submit(self.vm.wait, 60)
                self("halt")
                ended.result()
            self.vm = None
        else:
            self("halt")

    def see(self, pattern, seconds=30):
        try:
            return wait(lambda: re.search(pattern, self("tree")), pattern, seconds)
        except RuntimeError:
            self.shot("failed")
            raise

    def shot(self, name):
        if self.shots:
            self("shot", "-f", self.shots / (name + ".png"))

    def place(self, tree, label, first=False):
        """The middle of a label, of an open menu's if there is one."""
        pattern = BOX + '"' + re.escape(label.replace('"', '\\"')) + '"'
        hits = re.findall(pattern, tree.partition(" surface at ")[2]) or re.findall(pattern, tree)
        if hits:
            x, y, w, h = map(float, hits[0 if first else -1])
            return x + w / 2, y + h / 2

    def click(self, label, first=False):
        self.see('"' + re.escape(label) + '"')
        press(self, lambda tree: self.place(tree, label, first), label)
        time.sleep(.2)

    def beside(self, label, name):
        """Press label on the line of name."""
        def place(tree):
            at = self.place(tree, name)
            hits = [(float(x) + float(w) / 2, float(y) + float(h) / 2)
                    for x, y, w, h in re.findall(BOX + '"' + re.escape(label) + '"', tree)]
            return next((p for p in hits if at and abs(p[1] - at[1]) < 12), None)
        press(self, place, label)

    def height(self, label):
        return float(self.see(BOX + '"' + re.escape(label) + '"')[4])

    def outline(self, *names):
        """Follow names down the browser's list on the left. What a long list
        left above its top comes back with the wheel."""
        select_window(self, "My Garden")
        for name in names:
            if not self.place(self("tree"), name, True):
                self("input", "move 150 400", "wheel 0 2400")
            self.click(name, first=True)

    def keys(self, text):
        """Type no faster than it appears. Home keeps 16 events for a window
        that stands still, as one does on a busy Mac, and drops the rest."""
        for i in range(0, len(text), 4):
            events = []
            for c in text[i:i + 4]:
                code, shift = CODES[c]
                events += ["key 42 down"] * shift + [f"key {code} down", f"key {code} up"] + ["key 42 up"] * shift
            typed = text[:i + 4]
            before = self("tree").count(typed)
            self("input", *events)
            if i + 4 < len(text):
                wait(lambda: self("tree").count(typed) > before, "what was typed: " + typed)

    def replace(self, line, word, text, controls=True):
        """Double-click a word in the front editor and type over it. A line is
        drawn in pieces side by side. A file with constants has controls."""
        def at():
            return self.see(BOX + '"' + re.escape(line.replace('"', '\\"')) + '"').groups()

        # A window that just opened still moves into its place. The controls
        # push the text down once the compiler has read it.
        if controls:
            self.see('"View Source"')
        was = None
        while (now := at()) != was:
            was = now
            time.sleep(.1)
        x, y, w, h = map(float, was)
        end = x + w
        for a, b, c, _ in sorted(tuple(map(float, p)) for p in re.findall(BOX, self("tree"))):
            if b == y and abs(a - end) <= 2:
                end = a + c
        middle = line.index(word) + len(word) / 2
        self("input", f"move {round(x + (end - x) * middle / len(line))} {round(y + h / 2)}", *["down left", "up left"] * 2)
        time.sleep(.2)
        self.keys(text)
        self.see(re.escape(text))
        self.save()

    def save(self):
        # What was typed may still be on its way. Another editor may have
        # changes of its own.
        self.see('"Unsaved changes"')
        unsaved = self("tree").count('"Unsaved changes"')
        self("input", "key 125 down", "key 31 down", "key 31 up", "key 125 up")
        wait(lambda: self("tree").count('"Unsaved changes"') < unsaved, "the save")

    def edit(self, branch, text):
        self.outline(branch)
        self.click("app.g")
        self.click("Open")
        self.replace('fn greeting -> str = "Hello"', "Hello", text)

    def run(self, version, text):
        """Run a version and wait for its window to say text."""
        self.outline(version)
        self.see('"Weather   /   ' + version + '"')
        self.click("Run")
        self.see('visible \\S+ [^\\n]*"' + text + '"', 60)


def begin(d):
    d.boot()
    d.outline("File Systems")
    d.click("New Project...")
    d.see('"New project on this computer"')
    d.keys("Weather\n")
    d.see('"Weather   /   Main"[\\s\\S]*"This project is not shared with anyone."[\\s\\S]*"app.g"')
    d.shot("project")
    d.click("New Branch...")
    d.see('"New branch from what is saved here"')
    d.keys("Evening\n")
    d.see('"Weather   /   Evening"[\\s\\S]*"app.g"')
    d.run("Evening", "Hello")
    d.edit("Evening", "Good evening")
    d.shot("edited")
    for _ in range(8):
        d.beside("+", "SIZE")
    d.see('"const SIZE int = 40"')
    d.shot("control")
    d.save()
    d.edit("Main", "Good day")
    d.run("Main", "Good day")
    d.run("Evening", "Good evening")
    d.see('"Weather   ·   Evening, earlier save"')
    # Evening's text went from 32 to 40 with a control. Main's is 32.
    assert abs(d.height("Good evening") / d.height("Good day") - 1.25) < .05
    d.shot("both")
    print("Main and Evening ran side by side, beside an earlier save of Evening", flush=True)
    d.outline("Evening")
    d.click("Review...")
    d.see('"Weather   /   Review of Evening"[\\s\\S]*"One question is open."', 60)
    d.shot("question")


def finish(d):
    d.boot()
    d.outline("File Systems")
    d.see('"Weather"')
    d.outline("Weather", "Evening", "Review of Evening")
    d.see('"One question is open."', 60)
    d.click("Use Evening")
    d.see('"Every question is answered[^"]*"', 60)
    d.shot("answered")
    d.run("Review of Evening", "Good evening")
    d.shot("result")
    d.outline("Review of Evening")
    d.click("Finish Review")
    d.see('"Main has this result[^"]*"', 60)
    d.shot("finished")
    d.click("Open Main")
    d.see('"Weather   /   Main"')
    d.run("Main", "Good evening")
    d.shot("main")
    # Only Evening changed the size, so nobody was asked and Main has it.
    d.outline("Main")
    d.click("app.g")
    d.click("Open")
    d.see('"const SIZE int = 40"')
    print("Main runs what the review decided", flush=True)
    # Home has 64 data stacks, and an opening must give back what it takes.
    for i in range(70):
        d.click("Close")
        wait(lambda: d("tree").count('"View Source"') == 0, "the editor to close")
        d.click("Open")
        d.see('"View Source"')
    print("Opened a file 70 times more", flush=True)
    # Home keeps the check it opened that with. A document is text all the same.
    d.click("Close")
    d.outline("Settings", "Date & Time")
    d.click("+1 h")
    d.see('"Saved in your Clock document."')
    d.click("Edit as Text")
    d.see('"Clock"[\\s\\S]*"offset[^"]*"[\\s\\S]*"Saved"')
    # The editor would say so a frame or two after the text shows.
    time.sleep(.5)
    assert "could not check" not in d("tree"), d("tree")
    d.shot("text")
    d.click("Close")
    # A person says what to change, and a second change in the same words gets
    # a branch of its own. Nobody names or opens either.
    def start(name):
        d.click("New Conversation...")
        d.see('"What do you want to change')
        d.keys("draw a cloud\n")
        d.see(f'"Weather   /   {name}"[\\s\\S]*"You"[\\s\\S]*"draw a cloud"[\\s\\S]*"Let Agents Edit"')

    for name in ("Draw a cloud", "Draw a cloud 2"):
        d.outline("Weather")
        start(name)
    d.shot("conversations")
    d.halt()
    d.boot()
    waits = '"Your message waits. Agents cannot open this branch"'
    d.see(f'"Work"[\\s\\S]*"Weather   /   Draw a cloud 2"[\\s\\S]*{waits}[\\s\\S]*"Weather   /   Draw a cloud"[\\s\\S]*{waits}')
    d.shot("work")
    d.click("Weather   /   Draw a cloud")
    d.see('"Conversation"[\\s\\S]*"Weather   /   Draw a cloud"[\\s\\S]*"draw a cloud"')
    # The window has the same name as its first row.
    d("input", "move 111 91", "down left", "up left")
    d.see('"Work"')
    start("Draw a cloud 3")
    print("Two conversations made their own branches, and a restart offered both", flush=True)


def exercise(profile, shots, package):
    d = Desktop(profile, shots)
    try:
        d.install(package)
        for part in (begin, finish):
            part(d)
            assert ": fault" not in d.log(), d.log()[-3000:]
            d.halt()
    finally:
        d("halt", ok=False)
        if d.vm:
            d.vm.kill()
            d.vm.wait()
        d.link.unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, help="keep screenshots here")
    parser.add_argument("--package", type=Path, help="use the disk that this packaged Garden.app gives a person")
    args = parser.parse_args()
    out = args.out
    if out:
        out = out.resolve()
        out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="garden-project-") as tmp:
        exercise(Path(tmp), out, args.package)
