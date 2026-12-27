"""Change a G file's constants with controls in the text editor that Home opens."""
import argparse
import importlib.util
import re
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
spec = importlib.util.spec_from_file_location("controls", ROOT / "tests/source-controls.py")
controls = importlib.util.module_from_spec(spec)
spec.loader.exec_module(controls)
value = controls.value


class Instance(controls.Instance):
    def boot(self):
        programs = ["tests/text_editor/source/editor.g.bin", "programs/sys/compiler/constants.g.bin"]
        self.garden("boot", "offscreen=1", "incognito=1", "network=0", "service=0", "compositor=0", "gateway=1", "gpu=2",
                    *(f"prog{i}=/garden/_build/{p}" for i, p in enumerate(programs)),
                    "_build/apps/compositor.g.bin", "_build/apps/gateway.g.bin", "_build/apps/gpu.g.bin",
                    "_build/tests/text_editor/source.g.bin")

    def saved(self, count):
        self.said("file ends", count)
        return self.log().replace("\r", "").split("file:\n")[count].split("file ends")[0]


def exercise(g):
    g.wait('"FONT_SIZE"', value("FONT_SIZE", 14), value("LINE_HEIGHT", 21), value("MARGIN", 32), '"Saved"', timeout=45)
    g.shot("1-opened")

    # A control and the text are one draft, and Restore is of the file.
    g.click("+", "FONT_SIZE")
    g.wait(value("FONT_SIZE", 15), value("LINE_HEIGHT", 22), '"const FONT_SIZE int = 15 -- try 20', '"Unsaved changes"')
    g.click("Restore", "FONT_SIZE")
    g.wait('"const FONT_SIZE int = 14 -- try 20', '"Saved"', absent=('"Restore"',))
    g.click("View Source", "FONT_SIZE")
    g.write("const FONT_SIZE int = 20")
    g.wait(value("FONT_SIZE", 20), value("LINE_HEIGHT", 30), '"const FONT_SIZE int = 20 -- try 20')
    g.shot("2-changed")

    # Another person saves right after. A clean draft follows, and what
    # Restore puts back is then their text.
    g.click("Save")
    before = g.saved(1)
    assert "const FONT_SIZE int = 20 -- try 20\n" in before and "FONT_SIZE * 3 / 2" in before, before
    g.wait(value("FONT_SIZE", 18), value("MARGIN", 40), '"Saved"', absent=('"Restore"',))
    g.click("-", "MARGIN")
    g.wait(value("MARGIN", 39), '"Restore"')
    g.click("Restore", "MARGIN")
    g.wait('"const MARGIN int = 40', '"Saved"')

    # A save here keeps it, so what was opened can still come back.
    g.click("+", "MARGIN")
    g.wait(value("MARGIN", 41))
    g.click("Save")
    after = g.saved(2)
    assert "const FONT_SIZE int = 18 -- try 20\n" in after and "const MARGIN int = 41\n" in after, after
    g.wait('"Saved"', '"Restore"')
    g.click("Restore", "MARGIN")
    g.wait('"const MARGIN int = 40', '"Unsaved changes"')
    g.shot("3-restored")

    # Their next version finds a draft. Kept, it is a change to that version.
    g.wait('"Keep draft"')
    g.click("Keep draft")
    g.wait(value("MARGIN", 40), '"Restore"', '"Unsaved changes"', absent=('"Keep draft"',))
    g.click("Restore", "MARGIN")
    g.wait('"const MARGIN int = 50', '"Saved"', absent=('"Restore"',))

    # A version that a person chose in Home is what the controls show and what
    # Restore puts back. It stays a draft until it is saved.
    g.click("+", "MARGIN")
    g.wait(value("MARGIN", 51))
    g.click("Save")
    assert "const MARGIN int = 51\n" in g.saved(3)
    unsaved = '"Not saved yet[^"]*"'
    g.wait(value("MARGIN", 60), unsaved, absent=('"Restore"',))
    g.click("+", "MARGIN")
    g.wait(value("MARGIN", 61), '"Restore"')
    g.click("Restore", "MARGIN")
    g.wait('"const MARGIN int = 60', unsaved, absent=('"Restore"',))
    g.shot("4-chosen")
    g.click("Save")
    chosen = g.saved(4)
    assert "const FONT_SIZE int = 18\n\nconst MARGIN int = 60\n" in chosen, chosen


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, help="keep screenshots here")
    args = parser.parse_args()
    if args.out:
        args.out.mkdir(parents=True, exist_ok=True)
        args.out = args.out.resolve()
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="ec") as directory:
        g = Instance(Path(directory).name, args.out)
        try:
            g.boot()
            exercise(g)
            print("editor controls: ok")
        except Exception:
            print(g.console.read_text(errors="replace")[-3000:])
            raise
        finally:
            subprocess.run([BUILD / "garden", "halt", "-n", g.name], cwd=ROOT, capture_output=True, timeout=60)


if __name__ == "__main__":
    main()
