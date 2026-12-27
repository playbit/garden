"""Change a program's font size with a control and in its source, and run each draft."""
import argparse
import re
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
EDITOR = "_build/tests/source_controls.g.bin"


class Instance:
    def __init__(self, name, out):
        self.name, self.out = name, out
        self.console = BUILD / (name + ".console")

    def garden(self, op, *args):
        return subprocess.check_output([BUILD / "garden", op, "-n", self.name, *args], cwd=ROOT, text=True, timeout=120)

    def boot(self, tree):
        self.garden("boot", "offscreen=1", "incognito=1", "network=0", "service=0",
                    "compositor=0", "gateway=1", "source=2", "home=3", "gpu=4", "fs=5",
                    "_build/apps/compositor.g.bin", "_build/apps/gateway.g.bin", "_build/apps/source.bin",
                    EDITOR, "_build/apps/gpu.g.bin", "_build/apps/fs.g.bin")
        self.garden("src", "import", tree)

    def log(self):
        text = self.console.read_text(errors="replace")
        assert ": fault:" not in text and "panic" not in text, text[-3000:]
        return text

    def said(self, marker, count, timeout=25):
        until = time.monotonic() + timeout
        while self.log().count(marker) < count:
            assert time.monotonic() < until, (marker, self.log()[-700:])
            time.sleep(.02)

    def wait(self, *patterns, absent=(), timeout=10):
        """Return the tree once it has every pattern and none of absent."""
        until = time.monotonic() + timeout
        while True:
            tree = self.garden("tree")
            if all(re.search(p, tree) for p in patterns) and not any(re.search(p, tree) for p in absent):
                return tree
            assert time.monotonic() < until, (patterns, absent, re.findall(r'"([^"]*)"', tree), self.log()[-300:])
            time.sleep(.05)

    def places(self, label):
        found = re.findall(r'glyph-run at [^\n]*? visible ([\d.]+),([\d.]+) ([\d.]+)x([\d.]+) color \w+ "'
                           + re.escape(label) + '"', self.wait('"' + re.escape(label) + '"'))
        return [(float(x) + float(w) / 2, float(y) + float(h) / 2) for x, y, w, h in found]

    def click(self, label, beside=None):
        """Press label, on the line of beside when several have it."""
        self.press(self.beside(label, beside))

    def beside(self, label, name=None):
        """Where label is, once two frames agree."""
        until = time.monotonic() + 20
        before = None
        while True:
            at = self.places(label)
            if name:
                line = self.places(name)[0][1]
                at = [p for p in at if abs(p[1] - line) < 12]
            if at and at == before:
                return at[0]
            assert time.monotonic() < until, (label, name, at)
            before = at
            time.sleep(.05)

    def press(self, *places):
        """Press each place in turn, in one go."""
        self.garden("input", *(step for x, y in places
                               for step in (f"move {round(x)} {round(y)}", "down left", "up left")))

    def write(self, text):
        for c in text:
            self.garden("input", f"key 30 down {ord(c)} {c.encode().hex()}", f"key 30 up {ord(c)}")

    def undo(self, pattern):
        """Take steps back until the source has pattern again."""
        for _ in range(60):
            if re.search(pattern, self.garden("tree")):
                return
            self.garden("input", "key 125 down", f"key 44 down {ord('z')}", f"key 44 up {ord('z')}", "key 125 up")
            time.sleep(.05)
        raise AssertionError(pattern)

    def shot(self, name):
        if self.out:
            self.garden("shot", "-f", str(self.out / (name + ".png")))


def value(name, number):
    """A constant's line shows its name, then its value."""
    return rf'"{name}"[\s\S]*?"{number}"'


def exercise(g):
    drafts = 0

    def run():
        nonlocal drafts
        drafts += 1
        g.click("Try")
        g.said("controls: started a draft", drafts)
        g.wait('"Running this draft"', '"In the gard')

    g.wait('"FONT_SIZE"', '"LINE_HEIGHT"', '"MARGIN"', value("FONT_SIZE", 14), value("LINE_HEIGHT", 21), '"Saved"', timeout=45)
    run()
    g.shot("1-original")

    # The control changes the number, and what is worked out from it.
    g.click("+", "FONT_SIZE")
    g.wait(value("FONT_SIZE", 15), value("LINE_HEIGHT", 22), '"Unsaved changes"', '"Running an earlier draft"')
    # Presses that arrive together do not wait for a check each.
    g.press(*[g.beside("+", "FONT_SIZE")] * 5)
    g.wait(value("FONT_SIZE", 20), value("LINE_HEIGHT", 30))
    g.click("View Source", "FONT_SIZE")
    g.wait('"const FONT_SIZE int = 20 -- try 20')
    run()
    g.shot("2-control-and-source")

    # The definition is selected. Writing over it changes the control.
    g.write("const FONT_SIZE int = 24")
    g.wait(value("FONT_SIZE", 24), value("LINE_HEIGHT", 36), '"const FONT_SIZE int = 24 -- try 20')
    run()
    g.shot("3-typed")
    g.click("Save")
    g.said("controls: saved 0", 1)
    g.wait('"Saved"')

    # Restore puts back what the project's source has, and nothing else.
    g.click("Restore", "FONT_SIZE")
    g.wait(value("FONT_SIZE", 14), value("LINE_HEIGHT", 21), '"const FONT_SIZE int = 14 -- try 20')

    # An expression stays until a person gives it up.
    g.click("Replace...", "LINE_HEIGHT")
    g.wait('"Replace this with the number"', r'"const LINE_HEIGHT int = FONT_SIZE \* 3 / 2')
    g.shot("4-computed")
    g.click("Keep")
    g.wait(r'"const LINE_HEIGHT int = FONT_SIZE \* 3 / 2', absent=('"Replace this',))
    g.click("Replace...", "LINE_HEIGHT")
    g.click("Replace")
    g.wait('"const LINE_HEIGHT int = 21')
    g.click("+", "FONT_SIZE")
    g.wait(value("FONT_SIZE", 15), value("LINE_HEIGHT", 21))
    g.click("Restore", "LINE_HEIGHT")
    g.wait(r'"const LINE_HEIGHT int = FONT_SIZE \* 3 / 2', value("LINE_HEIGHT", 22))

    # Below zero is a number as well. A hexadecimal one keeps its notation
    # until the person replaces it, and undo brings it back.
    g.click("View Source", "MARGIN")
    g.write("const MARGIN int = 0")
    g.wait(value("MARGIN", 0))
    g.click("-", "MARGIN")
    g.wait(value("MARGIN", -1), '"const MARGIN int = -1')
    g.click("+", "MARGIN")
    g.wait('"const MARGIN int = 0')
    g.click("View Source", "MARGIN")
    g.write("const MARGIN int = 0x20")
    g.wait(value("MARGIN", 32), '"0x20"', '"const MARGIN int = 0x20')
    g.click("Replace...", "MARGIN")
    g.click("Replace")
    g.wait('"const MARGIN int = 32', absent=('"0x20"',))
    g.undo('"const MARGIN int = 0x20')
    g.wait(value("MARGIN", 32), '"0x20"')
    g.click("Restore", "MARGIN")
    g.wait('"const MARGIN int = 32', absent=('"0x20"',))

    # Text that is no G leaves no control. The program that runs stays.
    g.click("View Source", "MARGIN")
    g.wait('"const MARGIN int = 32')
    g.write("const MARGIN int = = 3")
    g.wait('"E001 reader.MARGIN:1', absent=(r'"\+"',))
    g.click("Try")
    g.said("controls: refused", 1)
    g.wait('"In the gardn"', '"Running an earlier draft"')
    assert len(re.findall('"E001 reader.MARGIN:1', g.garden("tree"))) == 1
    g.shot("5-invalid")
    g.undo('"const MARGIN int = 32')
    g.click("View Source", "MARGIN")
    g.write("const MARGIN int = LOST")
    g.wait('"E007 reader.MARGIN:1 Unresolved LOST', value("FONT_SIZE", 15), r'"\+"')
    g.undo('"const MARGIN int = 32')

    # A definition that its author took away does not come back by itself.
    g.click("View Source", "MARGIN")
    g.write("-- none")
    g.wait('"No longer in this file"', '"-- none')
    # The names that it had while it was written have no line.
    assert g.garden("tree").count('"No longer in this file"') == 1
    g.shot("6-removed")
    g.undo('"const MARGIN int = 32')

    # Presses on two controls keep their order and are all made.
    margin, size = g.beside("+", "MARGIN"), g.beside("+", "FONT_SIZE")
    g.press(margin, size, margin, size)
    g.wait(value("MARGIN", 34), value("FONT_SIZE", 17))
    margin, size = g.beside("-", "MARGIN"), g.beside("-", "FONT_SIZE")
    g.press(size, margin, size, margin)
    g.wait(value("MARGIN", 32), value("FONT_SIZE", 15))

    # Another program saved first. The draft survives and nothing is lost
    # until a person has compared the two.
    g.click("Edit Elsewhere")
    g.said("controls: edited elsewhere", 1)
    g.click("Save")
    g.wait('"Newer file"')
    g.shot("7-newer")
    g.click("Keep draft")
    g.click("Save")
    g.said("controls: saved 0", 2)
    g.wait('"Saved"', value("FONT_SIZE", 15))

    # The original corrects a word and changes the same number.
    g.click("Publish a Fix")
    # A draft that is no G has no definitions to compare, and stays.
    g.click("View Source", "MARGIN")
    g.write("const MARGIN int = = 3")
    g.wait('"E001 reader.MARGIN:1')
    g.click("Review Update")
    g.wait('"This draft and the update cannot be compared', '"const MARGIN int = = 3', '"const FONT_SIZE int = 15', '"Review Update"')
    g.undo('"const MARGIN int = 32')
    g.click("Review Update")
    g.wait('"Both you and the original changed this."')
    g.shot("8-update")
    # An edit made while Source plans the update is not in that plan.
    g.press(g.beside("Keep Mine"), g.beside("+", "MARGIN"))
    g.wait('"Your draft changed meanwhile', value("MARGIN", 33), '"const FONT_SIZE int = 15')
    g.click("Review Update")
    # The choice waits while the program that runs is another's.
    g.click("Try")
    g.click("Keep Mine")
    drafts += 1
    g.said("controls: took the update", 1)
    g.wait(value("FONT_SIZE", 15), value("LINE_HEIGHT", 22), value("MARGIN", 33))
    g.click("Restore", "MARGIN")
    g.wait('"const MARGIN int = 32')
    run()
    g.wait('"In the garden"')
    g.shot("9-updated")
    g.click("Restore", "FONT_SIZE")
    g.wait(value("FONT_SIZE", 16), value("LINE_HEIGHT", 24))

    # A press ends on the line of the constant after it, whose own line is
    # gone by then. Neither changes.
    g.click("View Source", "MARGIN")
    g.wait('"const MARGIN int = 32')
    for line in ("const NEAR int = 1", "const FAR int = 5", "const MARGIN int = 32"):
        g.write(line)
        if "MARGIN" not in line:
            g.garden("input", "key 28 down", "key 28 up")
    g.wait(value("NEAR", 1), value("FAR", 5))
    x, y = map(round, g.beside("+", "NEAR"))
    g.click("View Source", "NEAR")
    g.garden("input", f"move {x} {y}", "down left")
    g.write("-- gone")
    g.wait('"FAR"', absent=('"NEAR"',))
    assert abs(g.beside("+", "FAR")[1] - y) < 12
    g.garden("input", "up left")
    time.sleep(1)
    g.wait(value("FAR", 5), '"const FAR int = 5')


def measure(g, rounds):
    """Press a control and try the draft, over and over."""
    g.wait(value("FONT_SIZE", 14), '"Saved"', timeout=45)
    g.click("Try")
    g.said("controls: started a draft", 1)
    g.wait('"Running this draft"', '"In the gard')
    size = r'glyph-run at [^\n]*? visible [\d.]+,[\d.]+ ([\d.]+)x[\d.]+ color \w+ "In the gardn"'
    seen = []
    for i in range(rounds):
        checks = g.log().count("controls: checked in")
        g.click("+", "FONT_SIZE")
        g.said("controls: checked in", checks + 1)
        width = re.search(size, g.garden("tree"))[1]
        g.click("Try")
        begin = time.monotonic()
        while True:
            now = re.search(size, g.garden("tree"))
            if now and now[1] != width:
                break
            assert time.monotonic() - begin < 10
        seen.append(int(1e6 * (time.monotonic() - begin)))
    log = g.log()
    # The first check is of a cold compiler that Source has just built.
    for what, times in (("a press or key to its checked value", re.findall(r"checked in (\d+)", log)[1:]),
                        ("Try to the draft's start", re.findall(r"started a draft in (\d+)", log)[1:]),
                        ("Try to its new text on screen, seen from the Mac", seen)):
        times = sorted(map(int, times))
        print(f"{what}: median {times[len(times) // 2]} us, "
              f"p95 {times[len(times) * 95 // 100]} us, longest {times[-1]} us, {len(times)} times")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, help="keep screenshots here")
    parser.add_argument("--time", type=int, default=0, metavar="N", help="time N edits and drafts instead")
    args = parser.parse_args()
    if args.out:
        args.out.mkdir(parents=True, exist_ok=True)
        args.out = args.out.resolve()
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="sc") as directory:
        tree = Path(directory) / "src"
        tree.mkdir()
        for file in ("prelude.g", "sys.g", "std.g"):
            shutil.copy(ROOT / "src" / file, tree)
        # A draft and the two programs the editor starts are built from here.
        for name in ("std", "sys/compiler", "sys/fs", "sys/fs.g", "sys/home/drawings/volume.g"):
            source, target = ROOT / "src" / name, tree / name
            target.parent.mkdir(parents=True, exist_ok=True)
            if source.is_dir():
                shutil.copytree(source, target, ignore=shutil.ignore_patterns("*.binary.g"))
            else:
                shutil.copy(source, target)
        g = Instance(Path(directory).name, args.out)
        try:
            g.boot(tree)
            if args.time:
                measure(g, args.time)
                return
            exercise(g)
            print("\n".join(re.findall(r"controls: .*", g.log())))
        except Exception:
            print(g.console.read_text(errors="replace")[-4000:])
            raise
        finally:
            subprocess.run([BUILD / "garden", "halt", "-n", g.name], cwd=ROOT, capture_output=True, timeout=60)


if __name__ == "__main__":
    main()
