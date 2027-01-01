#!/usr/bin/env python3
"""Change the clock and the colors in Home's Settings and in the text editor, then reboot."""
import argparse
from importlib import import_module
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

home = import_module("home-drawings")
from desktop.recovery import caption_menu, select_window
garden, wait, click = home.garden, home.wait, home.click


def boot():
    home.boot()
    wait('"Your first drawing"')


def settings(page):
    select_window(garden, "My Garden")
    click("Settings...")
    click(page)


def date_and_time():
    settings("Date & Time")
    wait('"Display offset"')


def command(code, letter):
    garden("input", "key 125 down", f"key {code} down {ord(letter)}", f"key {code} up {ord(letter)}", "key 125 up")


def write(text):
    """Replace everything in the field that has the keys."""
    command(30, "a")
    for c in text:
        down = "key 28 down" if c == "\n" else f"key 30 down {ord(c)} {c.encode().hex()}"
        garden("input", down, "key 28 up" if c == "\n" else f"key 30 up {ord(c)}")


def rewrite(text):
    """Replace the text editor's whole document and save it."""
    write(text)
    wait('"Unsaved changes"')
    command(31, "s")
    wait('"Saved"')


def crowd(shot):
    """Fill Home with six drawings, ask it for a seventh window, then make eight projects."""
    for name in "abcdef":
        select_window(garden, "My Garden")
        time.sleep(.5)
        click("Drawings", first=True)
        time.sleep(.4)
        home.name("New Drawing", f"Crowd {name}")
        wait(rf'"Crowd {name}"[\s\S]*"Radius 3"', 60)
        # The new window is still sliding in.
        time.sleep(1.5)
    select_window(garden, "My Garden")
    time.sleep(.5)
    click("Date & Time", first=True)
    wait('"Display offset"')
    click("Edit as Text")
    wait('"Close a window to make room, then try again."')
    shot("crowded")
    click("Appearance")
    wait('"This desktop uses these colors."')
    assert "make room" not in garden("tree")
    click("This desktop", first=True)
    click("Edit as Text")
    wait('"Close a window to make room, then try again."')
    shot("crowded-appearance")
    print("Home said why a seventh window did not open")
    # Each window and each project holds channels, of CO_CHANNELS_MAX in
    # lang/co.h. Home ends when it has no more.
    for n in "abcdefgh":
        click("File Systems", first=True)
        home.name("New Project", f"Plan {n}")
        wait(rf'"Plan {n}   /   Main"[\s\S]*"app.g"', 60)
    shot("full")
    print("Home held six drawings and eight projects")


EVENING = (("Windows", "#FFFFFF", "#1E1E1E"), ("Text", "#000000", "#F0F0F0"), ("Accent", "#3C3C3C", "#2F6FD0"),
           ("Desktop", "#DADFE2", "#101418"), ("Window titles", "#3E4549", "#C8CDD2"), ("Skyview", "#8A9CA9", "#26323C"))


def appearance(shot):
    click("Appearance")
    wait('"This desktop uses these colors."')
    shot("builtin")
    click("Duplicate...")
    wait('"Name the copy"')
    write("Evening")
    click("Create")
    wait('"Edit as Text"')
    for name, old, new in EVENING:
        click(name)
        click(old)
        write(new + "\n")
        wait(f'"{new}"')
    wait('"Save or discard these changes to open another theme."')
    shot("trying")
    click("Save")
    wait('"Edit as Text"')
    click("Use on This Desktop")
    wait('"This desktop uses these colors."')
    shot("evening")
    click("Edit as Text")
    wait('"window = #1E1E1E"')
    rewrite("# Evening\nwindow = #1E1E1E\ntext = #F0F0F0\naccent = #FFD400\n")
    wait('"#FFD400"')
    shot("theme-edited")
    # Leaving the page closes the theme. Coming back opens it again.
    click("Storage")
    click("Appearance")
    wait('"#FFD400"')
    click("Copy Colors")
    click("This desktop")
    wait('"#2F6FD0"')
    # The last of the two is the color field, not its row.
    click("#26323C")
    command(47, "v")
    wait('"These changes have not been saved."')
    wait('"#FFD400"')
    shot("pasted")
    click("Discard")
    wait('"#2F6FD0"')
    # Text that is no document is refused with its reason.
    click("Duplicate...")
    wait('"Name the copy"')
    command(30, "a")
    command(46, "c")
    click("Cancel")
    click("#26323C")
    command(47, "v")
    wait('"Not pasted. Line 1 does not name one of the seven colors."')
    shot("refused-paste")
    # One color may come with spaces around it.
    click("Duplicate...")
    wait('"Name the copy"')
    write("  #8A1234  ")
    # Typing slides a partly hidden window into view.
    time.sleep(.5)
    command(30, "a")
    command(46, "c")
    click("Cancel")
    click("#26323C")
    command(30, "a")
    command(47, "v")
    wait('"#8A1234"')
    assert "Not pasted" not in garden("tree")
    garden("input", "key 28 down", "key 28 up")
    wait('"These changes have not been saved."')
    garden("halt")
    boot()
    settings("Appearance")
    wait('"This desktop uses these colors."')
    wait('"#2F6FD0"')
    shot("evening-rebooted")
    click("Built-in")
    click("Use on This Desktop")
    wait('"This desktop uses these colors."')
    click("Refresh")
    wait('"Evening"')
    # Two windows show the page. The front one keeps its own selection.
    click("This desktop")
    caption_menu(garden)
    click("Open in New Window")
    time.sleep(1.5)
    click("#FFFFFF")
    write("#123456\n")
    wait('"Windows"[\\s\\S]*"#123456"')
    shot("two-windows")
    click("Discard")
    wait('"This desktop uses these colors."')
    caption_menu(garden)
    click("Close Window")
    print("Home tried a theme, used it and kept it across a reboot")


def run(out, tree):
    def shot(label):
        garden("input", "move 5 5")
        time.sleep(.3)
        garden("shot", "-f", out / (label + ".png"))

    # Home compiles its filesystem service from the source graph.
    garden("boot", "offscreen=1", "network=0", "service=0", "gateway=0", "source=1",
           "_build/apps/gateway.g.bin", "_build/apps/source.bin")
    shutil.copytree(home.ROOT / "src", tree, ignore=shutil.ignore_patterns("c", "tests", ".base"))
    garden("src", "import", tree)
    garden("halt")
    boot()
    date_and_time()
    wait('"UTC\\+00:00"')
    wait('creates a Clock document')
    shot("default")
    for label in ("-1 h",) * 8:
        click(label)
    wait('"UTC-08:00"')
    wait('"Saved in your Clock document."')
    shot("saved")
    # Another program edits the same file. Date & Time follows its saves.
    click("Edit as Text")
    wait('"offset_minutes = -480"')
    rewrite("# mine\noffset_minutes = 120\n")
    wait('"UTC\\+02:00"')
    shot("edited")
    rewrite("offset_minutes = noon\n")
    wait('"Line 1 needs a whole number of minutes."')
    wait('"UTC\\+02:00"')
    shot("malformed")
    rewrite("offset_minutes = -480\n")
    wait('"UTC-08:00"')
    log = home.CONSOLE.read_text(errors="replace")
    assert ": fault:" not in log
    garden("halt")
    boot()
    date_and_time()
    wait('"UTC-08:00"')
    wait('"Saved in your Clock document."')
    shot("rebooted")
    click("UTC")
    wait('"UTC\\+00:00"')
    print("Home followed the text editor's saves and kept the offset across a reboot")
    appearance(shot)
    crowd(shot)
    assert ": fault:" not in home.CONSOLE.read_text(errors="replace")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=home.BUILD) as tmp, tempfile.TemporaryDirectory() as profile:
        out = args.out or Path(tmp)
        out.mkdir(parents=True, exist_ok=True)
        os.environ["GARDEN_PROFILE"] = profile
        disk = Path(profile) / "disk.img"
        with disk.open("xb") as f:
            f.truncate(1 << 30)
        link = home.BUILD / (home.NAME + ".store.img")
        link.symlink_to(disk)
        try:
            run(out, Path(tmp) / "src")
        finally:
            subprocess.run([home.BUILD / "garden", "halt", "-n", home.NAME], cwd=home.ROOT,
                           stdout=subprocess.DEVNULL, timeout=30)
            link.unlink(missing_ok=True)
