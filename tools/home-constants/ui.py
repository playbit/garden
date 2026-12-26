"""Drive both Home binaries through the same local agent port as home-settings.py."""
from importlib import import_module
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time


sys.path.insert(0, "tests")
settings = import_module("home-settings")
home = settings.home
garden, wait, click = home.garden, home.wait, home.click
mode = sys.argv[1]
g = mode == "g"
folder = Path(sys.argv[2])
launcher = folder / "home/app.bin"
cases = Path(__file__).parent / "cases"
out = folder / "shots"


def boot():
    garden("boot", "offscreen=1", "network=0", "service=0", "home=0", "gateway=1",
           "source=2", "gpu=3", "clipboard=4", "fs=5", launcher,
           "_build/apps/gateway.g.bin", "_build/apps/source.bin", "_build/apps/gpu.g.bin",
           "_build/apps/clipboard.g.bin", "_build/apps/fs.g.bin")
    home.wait_console(f"/garden/{launcher}.files,")
    wait('"Your first drawing"')
    time.sleep(.65)
    click("Settings...")


def shot(label):
    garden("input", "move 5 5")
    time.sleep(.6)
    garden("shot", "-f", out / (label + ".png"))
    (out / (label + ".tree")).write_text(garden("tree"))
    cells = garden("cells")
    print(label, next(line for line in cells.splitlines() if line.startswith("cell 0:")), flush=True)


def save(text, pattern, name):
    settings.command(30, "a")
    for i in range(0, len(text), 32):
        chunk = text[i:i+32]
        garden("input", f"key 30 down 97 {chunk.encode().hex()}", "key 30 up 97")
        time.sleep(.04)
    for line in text.splitlines():
        wait('"' + re.escape(line) + '"', 3)
    wait('"Unsaved changes"')
    start = time.perf_counter_ns()
    settings.command(31, "s")
    for _ in range(100):
        tree = garden("tree")
        if re.search(pattern, tree):
            print(name, (time.perf_counter_ns() - start) / 1e6, "ms", flush=True)
            wait('"Saved"')
            return
    raise AssertionError(pattern)


def clock():
    click("Date & Time")
    click("-1 h")
    wait('"Saved in your Clock document."')
    click("Edit as Text")
    wait("OFFSET_MINUTES" if g else "offset_minutes")
    winter = (cases / "clock.g").read_text() if g else "offset_minutes = -480\n"
    for i in range(6):
        summer = i % 2
        save(winter.replace("-8", "-7").replace("-480", "-420") if summer else winter,
             '"UTC-07:00"' if summer else '"UTC-08:00"', "clock")
    save(winter, '"UTC-08:00"', "clock")
    shot("clock")
    if g:
        home.wait_console(f"/garden/{launcher}#0,")
        line = next(line for line in home.CONSOLE.read_text().splitlines() if f"/garden/{launcher}#0," in line)
        print("native worker", line, flush=True)
    save("const OFFSET_MINUTES int = ?\n" if g else "offset_minutes = ?\n", "Repair the document", "error")
    wait('"UTC-08:00"')
    shot("error")
    save(winter, "Expression on line" if g else "Saved in your Clock", "repair")
    click("+15 m")
    if g:
        wait("Replace expression with")
        shot("confirm")
        click("Replace expression with UTC-07:45")
    wait('"UTC-07:45"')
    wait("= -465")
    shot("literal")
    garden("halt")
    boot()
    click("Date & Time")
    wait('"UTC-07:45"')


def appearance():
    click("Appearance")
    wait('"This desktop uses these colors."')
    click("Duplicate...")
    wait('"Name the copy"')
    settings.write("Evening")
    click("Create")
    wait('"Edit as Text"')
    click("Edit as Text")
    wait("WINDOW" if g else "window = #")
    palette = (cases / "reference.g").read_text() if g else (
        "window = #1E1E1E\ntext = #F0F0F0\naccent = #2F6FD0\ndesktop = #101418\n"
        "title = #C8CDD2\nsky = #26323C\nhighlight = #2F6FD0\n")
    for i in range(7):
        yellow = i % 2
        color = "FFD400" if yellow else "2F6FD0"
        save(palette.replace("2F6FD0", color), f'"#{color}"', "theme")
    shot("theme")
    save(palette.replace("2F6FD0", "?"), "Repair the document", "theme-error")
    wait('"#2F6FD0"')
    shot("theme-error")
    save(palette, '"Use on This Desktop"', "theme-repair")
    settings.command(17, "w")
    time.sleep(.8)
    click("Highlight")
    if g:
        wait('"Follow ACCENT"')
        shot("follow")
        click("Follow ACCENT")
    else:
        click("Accent")
    click("#2F6FD0")
    settings.write("#FFD400\n")
    wait('"#FFD400"')
    if not g:
        click("Highlight")
        click("#2F6FD0")
        settings.write("#FFD400\n")
    wait('"Save or discard these changes')
    shot("preview")
    tree = (out / "preview.tree").read_text()
    for label in ("Accent", "Highlight"):
        assert re.search(f'"{label}"\n[^\n]*"#FFD400"', tree)
    click("Save")
    wait('"Edit as Text"')
    click("Use on This Desktop")
    wait('"This desktop uses these colors."')
    shot("applied")
    if g:
        click("Highlight")
        click("Replace with literal")
        click("#FFD400")
        settings.write("#00C8FF\n")
        wait('"#00C8FF"')
        click("Save")
        wait('"Edit as Text"')
        click("Edit as Text")
        wait("HIGHLIGHT u32 = 0x00C8FF")
        shot("independent")
    garden("halt")
    boot()
    click("Appearance")
    wait('"This desktop uses these colors."')
    wait('"#FFD400"')
    click("Edit as Text")
    wait("HIGHLIGHT u32 = 0xFFD400" if g else "highlight = #FFD400")
    shot("reboot")


def run():
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as profile:
        os.environ["GARDEN_PROFILE"] = profile
        disk = Path(profile) / "disk.img"
        with disk.open("xb") as f:
            f.truncate(1 << 30)
        link = home.BUILD / (home.NAME + ".store.img")
        link.symlink_to(disk)
        print(home.NAME)
        try:
            garden("boot", "offscreen=1", "network=0", "service=0", "gateway=0", "source=1",
                   "_build/apps/gateway.g.bin", "_build/apps/source.bin")
            with tempfile.TemporaryDirectory(dir=home.BUILD) as private:
                tree = Path(private) / "src"
                shutil.copytree(folder / "src", tree, ignore=shutil.ignore_patterns("c", "tests", ".base"))
                garden("src", "import", tree)
            garden("halt")
            boot()
            clock()
            appearance()
        except Exception:
            if home.CONSOLE.exists():
                print(home.CONSOLE.read_text(errors="replace")[-1800:])
                if "on screen" in home.CONSOLE.read_text(errors="replace"):
                    shot("failed")
            raise
        finally:
            subprocess.run([home.BUILD / "garden", "halt", "-n", home.NAME], timeout=30)
            link.unlink(missing_ok=True)


if __name__ == "__main__":
    run()
