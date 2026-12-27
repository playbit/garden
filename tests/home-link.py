#!/usr/bin/env python3
"""Two people share projects between two installed Gardens. Everything after
the install happens in Home, with keys and presses, except that this script
stands in for whoever links the two: it starts and stops garden link, cuts
the power and loses a disk.

    python3 tests/home-link.py --out /tmp/link
"""
from importlib import import_module
import argparse
from pathlib import Path
import re
import shutil
import signal
import subprocess
import tempfile
import time

from desktop.recovery import press, wait

project = import_module("home-project")
BUILD, ROOT = project.BUILD, project.ROOT


class Garden(project.Desktop):
    def __init__(self, profile, shots, who):
        super().__init__(profile, shots)
        self.who = who

    def shot(self, name):
        super().shot(f"{name}-{self.who}")

    def cut(self):
        """Lose power."""
        pid = int((BUILD / (self.name + ".pid")).read_text())
        subprocess.run(["kill", "-9", str(pid)], check=True)
        wait(lambda: subprocess.run(["kill", "-0", str(pid)], capture_output=True).returncode, "the power cut")
        time.sleep(.5)

    def gone(self, pattern, seconds=30):
        wait(lambda: not re.search(pattern, self("tree")), "no " + pattern, seconds)

    def make(self, name):
        self.outline("File Systems")
        self.click("New Project...")
        self.see('"New project on this computer"')
        self.keys(name + "\n")
        self.see(f'"{name}   /   Main"[\\s\\S]*"app.g"')

    def branch(self, start, name):
        """From the version start, or from the one on the page."""
        if start:
            self.outline(start)
        self.click("New Branch...")
        self.see('"New branch from what is saved here"')
        self.keys(name + "\n")
        there = f'"[^"]*   /   {name}"[\\s\\S]*"app.g"'
        while "Somebody saved here since" in self.see(there + '|"Somebody saved here since[^"]*"')[0]:
            # What the other Garden sent a moment ago is on the page by now.
            time.sleep(3)
            self.click("Create")
            time.sleep(1)

    def page(self, name):
        self.outline("File Systems", name)
        self.see('"[^"]*(?:linked to this one|no longer shared|not shared with anyone)[^"]*"')

    def share(self, name):
        self.page(name)
        self.click("Share...")
        self.see('"Share this project\\?"')
        self.shot("ask")
        self.click("Share")
        self.see('"Every Garden linked to this one can have this project[^"]*"')

    def accept(self, name):
        self.outline("File Systems")
        self.see(f'"{name} is on the Garden linked to this one."')
        self.shot("offer")

        def below(tree):
            """The button of this offer. Others may be offered too."""
            y = self.place(tree, f"{name} is on the Garden linked to this one.")[1]
            hits = [tuple(map(float, h)) for h in re.findall(project.BOX + '"Open Here"', tree)]
            return min(((b, a + w / 2, b + h / 2) for a, b, w, h in hits if b > y), default=(0, None))[1:]

        press(self, below, "Open Here")
        self.see(f'"{name}   /   Main"[\\s\\S]*"app.g"', 60)

    def says(self, project, version, text):
        """Run a version here and read its window."""
        self.outline(version)
        self.see(f'"{project}   /   {version}"[\\s\\S]*"app.g"')
        self.click("Run")
        self.see('visible \\S+ [^\\n]*"' + text + '"', 60)

    def change(self, version, was, text):
        self.outline(version)
        self.click("app.g")
        self.click("Open")
        # A double click takes one word.
        word = was.split()[-1]
        self.replace(f'fn greeting -> str = "{was}"', word, text.removeprefix(was.removesuffix(word)))


class Link:
    """garden link, as a person starts and stops it."""

    def __init__(self, a, b):
        self.names = [a.name, b.name]
        self.running = None

    def join(self):
        self.running = subprocess.Popen([BUILD / "garden", "link", "-w", "3600", *self.names], cwd=ROOT,
                                        stdout=subprocess.DEVNULL)

    def part(self):
        if self.running:
            self.running.send_signal(signal.SIGKILL)
            self.running.wait()
            self.running = None


def meet(anna, ben, link):
    anna.boot()
    ben.boot()
    anna.make("Weather")
    anna.branch("Main", "Evening")
    anna.make("Diary")
    anna.page("Weather")
    assert '"Share..."' not in anna("tree"), "nobody is there to share with"
    link.join()
    anna.share("Weather")
    ben.accept("Weather")
    # Only what she shared is named there.
    ben.outline("File Systems")
    assert "Diary" not in ben("tree") and "Open Here" not in ben("tree")
    ben.shot("joined")
    # A page of the project looks for what arrived.
    ben.outline("Weather")
    ben.see('"Evening"')
    ben.change("Evening", "Hello", "Good evening")
    anna.outline("File Systems", "Weather")
    anna.says("Weather", "Evening", "Good evening")
    anna.shot("received")
    # The other way, a project of his, over the same link.
    ben.make("Clock")
    ben.share("Clock")
    anna.accept("Clock")
    anna.branch(None, "Night")
    ben.outline("File Systems", "Clock")
    ben.see('"Night"')
    print("Each shared a project, and each has the other's saves", flush=True)


def apart(anna, ben, link):
    link.part()
    anna.outline("File Systems", "Weather")
    anna.change("Evening", "Good evening", "Good night")
    ben.outline("File Systems", "Weather")
    ben.branch("Main", "Dawn")
    ben.change("Dawn", "Hello", "Good morning")
    time.sleep(1)
    for garden in (anna, ben):
        garden.cut()
        garden.boot()
    link.join()
    anna.outline("File Systems", "Weather")
    anna.see('"Dawn"', 60)
    anna.says("Weather", "Dawn", "Good morning")
    ben.outline("File Systems", "Weather")
    ben.says("Weather", "Evening", "Good night")
    print("Both lost power after working apart, and have each other's work", flush=True)


def stop(anna, ben):
    anna.page("Weather")
    anna.click("Stop Sharing")
    anna.see('"This project is no longer shared[^"]*"')
    anna.shot("stopped")
    ben.outline("File Systems", "Weather")
    ben.branch("Main", "Noon")
    ben.outline("Weather")
    anna.outline("Weather")
    anna.branch("Main", "Night")
    anna.outline("Weather")
    time.sleep(5)
    assert '"Noon"' not in anna("tree") and '"Night"' not in ben("tree")
    anna.share("Weather")
    anna.see('"Noon"')
    ben.see('"Night"')
    # One transport for each shared project, however often she changed her mind.
    log = anna.log()
    time.sleep(3)
    assert anna.log().count("fspeer: this mount writes as") == log.count("fspeer: this mount writes as")
    print("Nothing came or went while she did not share", flush=True)


def lose(anna, ben, link, blank):
    """Ben's disk is gone. His own saves come back from Anna's."""
    link.part()
    ben.cut()
    shutil.copyfile(blank, ben.profile / "disk.img")
    ben.boot()
    link.join()
    ben.accept("Weather")
    ben.see('"Dawn"[\\s\\S]*"Noon"')
    ben.says("Weather", "Dawn", "Good morning")
    ben.change("Dawn", "Good morning", "Good day")
    anna.outline("File Systems", "Weather")
    anna.says("Weather", "Dawn", "Good day")
    ben.shot("back")
    print("Ben lost his disk and has the project again, his own saves too", flush=True)


def story(tmp, shots, package):
    gardens = []
    for who in ("anna", "ben"):
        profile = tmp / who
        profile.mkdir()
        gardens.append(Garden(profile, shots, who))
    anna, ben = gardens
    link = Link(anna, ben)
    try:
        anna.install(package)
        blank = tmp / "blank.img"
        for copy in (blank, ben.profile / "disk.img"):
            subprocess.run(["cp", "-c", anna.profile / "disk.img", copy], check=True)
        meet(anna, ben, link)
        apart(anna, ben, link)
        stop(anna, ben)
        lose(anna, ben, link, blank)
        for garden in gardens:
            assert not re.search(r": fault|assert failed|fspeer: refused\r?\n", garden.log()), garden.log()[-3000:]
            garden.halt()
    finally:
        link.part()
        for garden in gardens:
            garden("halt", ok=False)
            garden.link.unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, help="keep screenshots here")
    parser.add_argument("--package", type=Path, help="use the disk that this packaged Garden.app gives a person")
    args = parser.parse_args()
    if args.out:
        args.out = args.out.resolve()
        args.out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="garden-link-") as directory:
        story(Path(directory), args.out, args.package)
