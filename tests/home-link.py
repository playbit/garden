#!/usr/bin/env python3
"""Two people pair two installed Gardens and share projects between them.
Everything after the install happens in Home, with keys and presses, except
that this script stands in for the computer and for whoever links the two. It
unlocks each vault, starts and stops garden link, cuts the power and loses a
disk.

Home pairs and shares only for a person, and what garden input presses is an
agent's. An input= script counts as a person's (tests/home-agents.py). Its
times count from Bedrock's start and such a Garden builds nothing, so each
Garden starts again for it, and as usual when it has to run a program. The
person has to know beforehand where to press (WHERE).

    python3 tests/home-link.py --out /tmp/link
"""
from importlib import import_module
import argparse
import os
from pathlib import Path
import re
import shutil
import select
import signal
import socket
import subprocess
import tempfile
import threading
import time

from desktop.recovery import press, wait

project = import_module("home-project")
BUILD, ROOT = project.BUILD, project.ROOT


IGNORED = "home: only a person can press Share"
UNPAIRED = "home: only a person can pair Gardens"
SHARED = '"Each of these Gardens can change this project[^"]*"'

# From the heading of the pairing page to the left end of a button's label.
WHERE = {"Pair with a Garden...": (29, 52), "choose": (29, 76), "Look Again": (29, 100), "They Match": (29, 140),
         "Rename...": (324, 72)}
LINE = 24  # and one more line above them says with whom she pairs again
# With input= a Garden is no verified installation: the desktop on its disk gets
# no vault, and nothing is built. So the person's comes from the Mac, with the
# same data, and so does what Home starts.
PARTS = {"home": "programs/sys/home/drawings.g", "gpu": "apps/gpu.g", "gateway": "apps/gateway.g",
         "vault": "apps/vault.g", "clipboard": "apps/clipboard.g"}
STARTS = [f"sys/home/{name}" for name in
          ("document", "projects", "drawings/volume", "launch/starter", "review/worker", "versions/worker")]
NAME = "(?:Blue|Green|Red|Golden|Silver|White|Black|Purple|Orange|Pink|Brown|Gray|Yellow|Copper|Violet|Amber) [A-Z][a-z]+"


class Garden(project.Desktop):
    def __init__(self, profile, shots, who):
        super().__init__(profile, shots)
        self.who = who
        self.secret = profile / "device.secret"
        self.secret.touch(mode=0o600)
        self.secret.write_bytes(os.urandom(32))

    def boot(self, *extra):
        super().boot(*extra)
        self.unlock()

    def unlock(self):
        """What Garden.app does with the secret in the Mac's keychain
        (docs/vault.md). The answer is 0, 6, the kind, a status and the tag."""
        tag = os.urandom(4)
        with socket.socket(socket.AF_UNIX) as vault:
            vault.settimeout(20)
            vault.connect(str(BUILD / (self.name + ".vault")))
            vault.sendall(b"\0\x25\1" + tag + self.secret.read_bytes())
            answer = vault.recv(8, socket.MSG_WAITALL)
        assert answer == b"\0\6\1\0" + tag, f"the vault answered {answer.hex()}"

    def shot(self, name):
        super().shot(f"{name}-{self.who}")

    ENTRY = "paired.main"

    def copy(self, tree):
        """The same desktop under the label that a start with PARTS gives its data."""
        super().copy(tree)
        (tree / "paired.g").write_text("""fn main ready wchan int = {
  use sys.desktop.root
  bedrock sys.platform.BEDROCK
  try sendraw ready (encode (prog sys.fs.main)) None
  root.run ready (binary sys.platform.SOURCE) root.Start { prog sys.home.drawings.session, root.Drawings } None
}
""")

    def install(self):
        super().install(None)
        subprocess.run(["cp", "-c", self.profile / "disk.img", self.profile / "blank.img"], check=True)

    def lose(self):
        """Lose power, and the disk with it."""
        self.cut()
        shutil.copyfile(self.profile / "blank.img", self.profile / "disk.img")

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
        self.see('"[^"]*(?:can change this project|no longer shared|not shared with anyone)[^"]*"')

    def ask(self, name, friend):
        """Where a person has to press to share."""
        self.page(name)
        self.click(f"Share with {friend}...")
        self.see('"Share this project\\?"')
        return self.place(self("tree"), "Share")

    def person(self, *presses):
        """Start with a person who presses at those places so many seconds from now."""
        self.until = time.monotonic() + presses[-1][0]
        script = BUILD / (self.name + ".input")
        script.write_text("".join(f"{round(1000 * seconds) + 100 * i} {event}\n" for seconds, (x, y) in presses
                                  for i, event in enumerate((f"move {round(x)} {round(y)}", "down left", "up left"))))
        try:
            self.boot(f"input={script.relative_to(ROOT)}", "peer=0", *(f"{role}={i}" for i, role in enumerate(PARTS)),
                      *(f"prog{i}=/garden/_build/programs/{path}.g.bin" for i, path in enumerate(STARTS)),
                      *(f"_build/{path}.bin" for path in PARTS.values()))
        finally:
            script.unlink()

    def share(self, name, friend, at):
        """The question has to be on screen when the person presses."""
        assert self.ask(name, friend) == at, f"Share is at {self.place(self('tree'), 'Share')}, not {at}"
        assert time.monotonic() < self.until, "the person pressed too early"

    def shared(self):
        self.see(SHARED, max(0, self.until - time.monotonic()) + 20)

    def pairing(self):
        """The page of the other Gardens, and where its heading is."""
        self.outline("Instances")
        self.see('"Paired Gardens"[\\s\\S]*"Pair with a Garden..."')
        return self.corner("Paired Gardens")

    def corner(self, label):
        """The left end of the last label that matches."""
        x, y, w, h = map(float, re.findall(project.BOX + f'"{label}"', self("tree"))[-1])
        return x, y + h / 2

    def called(self, seconds):
        """What this Garden goes by while its page is open."""
        return self.see('"This is (' + NAME + ')[^"]*"', seconds)[1]

    def symbols(self):
        return re.findall('color \\w+ "([A-Z][a-z]+)"', self("tree").partition('"Do both screens')[2])[:4]

    def button(self, label, name, down=0):
        """This button has to be where the person will press."""
        self.see(f'"{label}"')
        (x, y), (left, top) = self.corner(label), self.corner("Paired Gardens")
        assert (x - left, y - top - down) == WHERE[name], f"{name} is at {(x - left, y - top - down)}, not {WHERE[name]}"

    def ignores(self, label):
        """A press by an agent changes nothing."""
        before = self.log().count(UNPAIRED)
        self.click(label)
        wait(lambda: self.log().count(UNPAIRED) > before, "the ignored press on " + label)
        self.see(f'"{label}"')

    def rename(self, name):
        """A person opened the question."""
        self.see('"Your name for this Garden"', max(1, self.until - time.monotonic()) + 20)
        self.keys(name + "\n")
        self.see(f'"{name}"[\\s\\S]*"Connected"')
        self.gone('"Paired with[^"]*"')  # which asks for a name

    def accept(self, name, friend):
        self.outline("File Systems")
        self.see(f'"{name} is shared by {friend}"')
        self.shot("offer")

        def below(tree):
            """The button of this offer. Others may be offered too."""
            y = self.place(tree, f"{name} is shared by {friend}")[1]
            hits = [tuple(map(float, h)) for h in re.findall(project.BOX + '"Open Here"', tree)]
            return min(((b, a + w / 2, b + h / 2) for a, b, w, h in hits if b > y), default=(0, None))[1:]

        press(self, below, "Open Here")
        self.see(f'"{name}   /   Main"[\\s\\S]*"app.g"', 60)

    def says(self, project, version, text):
        """Run a version here and read its window."""
        self.outline(version)
        self.see(f'"{project}   /   {version}"[\\s\\S]*"app.g"')
        self.click("Try It")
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


class Tap:
    """A link that keeps what goes over it."""

    def __init__(self, a, b):
        self.ends = [BUILD / (g.name + ".peer.sock") for g in (a, b)]
        self.bytes = [b"", b""]

    def join(self):
        self.stopped = False
        self.sockets = []
        for path in self.ends:
            s = socket.socket(socket.AF_UNIX)
            s.connect(str(path))
            self.sockets.append(s)
        self.threads = [threading.Thread(target=self.carry, args=(i,)) for i in (0, 1)]
        for t in self.threads:
            t.start()

    def carry(self, i):
        while not self.stopped:
            if select.select([self.sockets[i]], [], [], .2)[0]:
                data = self.sockets[i].recv(65536)
                if not data:
                    return
                self.bytes[i] += data
                self.sockets[1 - i].sendall(data)

    def part(self):
        self.stopped = True
        for t in self.threads:
            t.join()
        for s in self.sockets:
            s.close()


def again(link, *gardens):
    """Start as usual, linked."""
    link.part()
    for garden in gardens:
        garden.halt()
        garden.boot()
    link.join()


def pair(anna, ben, link, first, names, doubt=False, down=0):
    """Both open the page, Anna chooses Ben's Garden, both agree, and those in
    names call the other so. With doubt Ben does not agree the first time."""
    link.part()
    for garden in (anna, ben):
        garden.halt()
    left, top = anna.heading
    at, his = ({name: (left + x + 5, top + y + d) for name, (x, y) in WHERE.items()} for d in (down, 0))
    start = time.monotonic() + 75
    late = start + 70 if doubt else start + 10
    for garden, places, opens in ((anna, at, first), (ben, his, his["Pair with a Garden..."])):
        presses = [(start, opens)]
        if doubt:
            presses += [(start + 25, places["choose"])] * (garden is anna) + [(start + 50, places["Look Again"])]
        presses += [(late, places["choose"])] * (garden is anna) + [(late + 20, places["They Match"])]
        if garden in names:
            presses.append((late + 40, his["Rename..."]))
        garden.person(*((when - time.monotonic(), place) for when, place in presses))
    for garden in (anna, ben):
        garden.outline("Instances")
        garden.see('"Paired Gardens"')
    link.join()
    there = [garden.called(max(1, start - time.monotonic()) + 20) for garden in (anna, ben)][1]
    anna.see(f'"{there} is here[^"]*"')
    anna.button(f"Pair with {there}", "choose", down)
    anna.shot("found")
    if doubt:
        anna.ignores(f"Pair with {there}")
        assert time.monotonic() < start + 25, "the person chose too early"
        for garden in (anna, ben):
            garden.see('"Do both screens show[^"]*"', max(1, start + 25 - time.monotonic()) + 20)
        anna.ignores("They Match")
        ben.click("They Don't")
        for garden in (anna, ben):
            garden.see('"This attempt ended without a pairing[^"]*"')
            garden.button("Look Again", "Look Again")
        anna.shot("ended")
        anna.ignores("Look Again")
        assert time.monotonic() < start + 50, "the person looked again too early"
        anna.see(f'"{there} is here[^"]*"', max(1, start + 50 - time.monotonic()) + 20)
        anna.button(f"Pair with {there}", "choose")
        assert time.monotonic() < late, "the person chose too early"
    symbols = []
    for garden in (anna, ben):
        garden.see('"Do both screens show[^"]*"', max(1, late - time.monotonic()) + 20)
        garden.button("They Match", "They Match", down if garden is anna else 0)
        garden.shot("symbols")
        symbols.append(garden.symbols())
    assert len(symbols[0]) == 4 and symbols[0] == symbols[1], symbols
    assert time.monotonic() < late + 20, "the person agreed too early"
    for garden in (anna, ben):
        garden.see('"Paired with[^"]*"', max(1, late + 20 - time.monotonic()) + 20)
        garden.see('"Connected"')
        if garden in names:
            garden.button("Rename...", "Rename...")
    assert time.monotonic() < late + 40, "the person named the other too early"
    for garden, name in names.items():
        garden.rename(name)


def meet(anna, ben, link):
    anna.boot()
    ben.boot()
    anna.make("Weather")
    anna.branch("Main", "Evening")
    anna.make("Diary")
    anna.page("Weather")
    assert "Share with" not in anna("tree"), "nobody is there to share with"
    ben.make("Clock")
    link.join()
    anna.heading = anna.pairing()
    assert ben.pairing() == anna.heading
    anna.button("Pair with a Garden...", "Pair with a Garden...")
    anna.shot("alone")
    anna.ignores("Pair with a Garden...")
    assert "Stop Looking" not in anna("tree"), "an agent looks for a Garden"
    x, y = anna.corner("Pair with a Garden...")
    pair(anna, ben, link, (x + 5, y), {anna: "Ben", ben: "Anna"}, doubt=True)
    anna.shot("paired")
    at = anna.ask("Weather", "Ben")
    anna.shot("ask")
    anna.click("Share")
    wait(lambda: IGNORED in anna.log(), "the ignored press")
    assert not re.search(SHARED, anna("tree")), "an agent shared a project"
    link.part()
    for garden in (anna, ben):
        garden.halt()
        garden.person((45, at))
    link.join()
    # Each shares a project of theirs, over the one link.
    anna.share("Weather", "Ben", at)
    ben.share("Clock", "Anna", at)
    anna.shared()
    ben.shared()
    ben.accept("Weather", "Anna")
    # Only what she shared is named there.
    ben.outline("File Systems")
    assert "Diary" not in ben("tree") and "Open Here" not in ben("tree")
    ben.shot("joined")
    anna.accept("Clock", "Ben")
    anna.branch(None, "Night")
    again(link, anna, ben)
    # A page of the project looks for what arrived.
    ben.outline("File Systems", "Weather")
    ben.see('"Evening"')
    ben.change("Evening", "Hello", "Good evening")
    anna.outline("File Systems", "Weather")
    anna.says("Weather", "Evening", "Good evening")
    anna.shot("received")
    ben.outline("File Systems", "Clock")
    ben.see('"Night"')
    print("Each shared a project, and each has the other's saves", flush=True)
    return at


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


def stop(anna, ben, link, at):
    link.part()
    anna.halt()
    anna.person((60, at))
    link.join()
    ben.page("Weather")
    anna.page("Weather")
    anna.click("Stop Sharing with Ben")
    anna.see('"This project is no longer shared[^"]*"')
    anna.shot("stopped")
    ben.see('"[^"]*no longer shares it"')
    ben.branch("Main", "Noon")
    ben.outline("Weather")
    anna.branch("Main", "Dusk")
    anna.outline("Weather")
    time.sleep(5)
    assert '"Noon"' not in anna("tree") and '"Dusk"' not in ben("tree")
    anna.share("Weather", "Ben", at)
    anna.shared()
    anna.see('"Noon"')
    ben.see('"Dusk"')
    # One transport for each shared project, however often she changed her mind.
    log = anna.log()
    time.sleep(3)
    assert anna.log().count("fspeer: this mount writes as") == log.count("fspeer: this mount writes as")
    again(link, anna)
    print("Nothing came or went while she did not share", flush=True)


def stranger(anna, carol, link):
    """Carol's Garden is linked instead of Ben's. She learns nothing from it."""
    link.part()
    carol.boot()
    tap = Tap(anna, carol)
    tap.join()
    try:
        anna.pairing()
        carol.pairing()
        anna.see('"Ben"[\\s\\S]*"Not connected"')
        time.sleep(8)
        anna.see('"Ben"[\\s\\S]*"Not connected"')
        carol.outline("File Systems")
        assert not re.search("Open Here|Weather|Diary|Clock", carol("tree"))
    finally:
        tap.part()
    assert len(tap.bytes[0]) > 30, "Anna's Garden did not call"
    for word in (b"Weather", b"Diary", b"Clock", b"Evening", b"Anna", b"Ben", b"greeting"):
        assert word not in tap.bytes[0], word
    finish(carol)
    link.join()
    anna.pairing()
    anna.see('"Ben"[\\s\\S]*"Connected"', 60)
    print(f"Carol got {len(tap.bytes[0])} bytes, and nothing in them", flush=True)


def lose(anna, ben, link):
    """Ben's disk is gone, and his vault with it. They pair again, which is all
    that his Garden needs to get his own saves back from Anna's."""
    link.part()
    ben.lose()
    ben.boot()
    link.join()
    anna.pairing()
    x, y = anna.corner("Pair Again")
    pair(anna, ben, link, (x + 5, y), {ben: "Anna"}, down=LINE)
    anna.pairing()
    assert len(re.findall('"Pair Again"', anna("tree"))) == 1, "Ben is there twice"
    ben.accept("Weather", "Anna")
    ben.see('"Dawn"[\\s\\S]*"Noon"')
    again(link, anna, ben)
    ben.outline("File Systems", "Weather")
    ben.says("Weather", "Dawn", "Good morning")
    ben.change("Dawn", "Good morning", "Good day")
    anna.outline("File Systems", "Weather")
    anna.says("Weather", "Dawn", "Good day")
    ben.shot("back")
    print("Ben lost his disk, paired again and has the project, his own saves too", flush=True)


def story(anna, ben, link, carol=None):
    at = meet(anna, ben, link)
    if carol:
        stranger(anna, carol, link)
    apart(anna, ben, link)
    stop(anna, ben, link, at)
    lose(anna, ben, link)


def finish(garden):
    assert not re.search(r": fault|assert failed|fspeer: refused\r?\n", garden.log()), garden.log()[-3000:]
    garden.halt()


def one_mac(tmp, shots):
    gardens = []
    for who in ("anna", "ben", "carol"):
        profile = tmp / who
        profile.mkdir()
        gardens.append(Garden(profile, shots, who))
    link = Link(*gardens[:2])
    try:
        for garden in gardens:
            garden.install()
        story(*gardens[:2], link, gardens[2])
        for garden in gardens[:2]:
            finish(garden)
    finally:
        link.part()
        for garden in gardens:
            garden("halt", ok=False)
            garden.link.unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, help="keep screenshots here")
    args = parser.parse_args()
    if args.out:
        args.out = args.out.resolve()
        args.out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="garden-link-") as directory:
        one_mac(Path(directory), args.out)
