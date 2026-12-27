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

    def said(self, marker, count, timeout=60):
        until = time.monotonic() + timeout
        while self.log().count(marker) < count:
            assert time.monotonic() < until, (marker, self.log()[-3000:])
            time.sleep(.02)

    def wait(self, *patterns, absent=(), timeout=20):
        """Return the tree once it has every pattern and none of absent."""
        until = time.monotonic() + timeout
        while True:
            tree = self.garden("tree")
            if all(re.search(p, tree) for p in patterns) and not any(re.search(p, tree) for p in absent):
                return tree
            assert time.monotonic() < until, (patterns, absent, re.findall(r'"([^"]*)"', tree), self.log()[-1500:])
            time.sleep(.05)

    def places(self, label):
        found = re.findall(r'glyph-run at [^\n]*? visible ([\d.]+),([\d.]+) ([\d.]+)x([\d.]+) color \w+ "'
                           + re.escape(label) + '"', self.wait('"' + re.escape(label) + '"'))
        return [(float(x) + float(w) / 2, float(y) + float(h) / 2) for x, y, w, h in found]

    def click(self, label, beside=None):
        """Press label, on the line of beside when several have it."""
        until = time.monotonic() + 20
        before = None
        while True:
            at = self.places(label)
            if beside:
                line = self.places(beside)[0][1]
                at = [p for p in at if abs(p[1] - line) < 12]
            # Press once two frames agree where it is.
            if at and at == before:
                break
            assert time.monotonic() < until, (label, beside, at)
            before = at
            time.sleep(.05)
        x, y = map(round, at[0])
        self.garden("input", f"move {x} {y}", "down left", "up left")

    def write(self, text):
        for c in text:
            self.garden("input", f"key 30 down {ord(c)} {c.encode().hex()}", f"key 30 up {ord(c)}")

    def shot(self, name):
        if self.out:
            self.garden("screenshot", str(self.out / (name + ".png")))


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

    g.wait('"FONT_SIZE"', '"LINE_HEIGHT"', '"MARGIN"', value("FONT_SIZE", 14), value("LINE_HEIGHT", 21), '"Saved"', timeout=90)
    run()
    g.shot("1-original")

    # The control changes the number, and what is worked out from it.
    g.click("+", "FONT_SIZE")
    g.wait(value("FONT_SIZE", 15), value("LINE_HEIGHT", 22), '"Unsaved changes"', '"Running an earlier draft"')
    # A second and a third press can arrive before a check is done.
    for _ in range(5):
        g.click("+", "FONT_SIZE")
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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, help="keep screenshots here")
    args = parser.parse_args()
    if args.out:
        args.out.mkdir(parents=True, exist_ok=True)
        args.out = args.out.resolve()
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="sc") as directory:
        tree = Path(directory) / "src"
        tree.mkdir()
        for file in ("prelude.g", "sys.g", "std.g"):
            shutil.copy(ROOT / "src" / file, tree)
        shutil.copytree(ROOT / "src/std", tree / "std")
        g = Instance(Path(directory).name, args.out)
        try:
            g.boot(tree)
            exercise(g)
            print("\n".join(re.findall(r"controls: .*", g.log())))
        finally:
            subprocess.run([BUILD / "garden", "halt", "-n", g.name], cwd=ROOT, capture_output=True, timeout=60)


if __name__ == "__main__":
    main()
