#!/usr/bin/env python3
"""Change the clock in Home's Settings, reboot and find the same offset."""
import argparse
from importlib import import_module
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

home = import_module("home-drawings")
from desktop.recovery import select_window
garden, wait, click = home.garden, home.wait, home.click


def date_and_time():
    home.wait('"Your first drawing"')
    select_window(garden, "My Garden")
    click("Settings...")
    click("Date & Time")
    wait('"Display offset"')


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
    home.boot()
    date_and_time()
    wait('"UTC\\+00:00"')
    wait('creates a Clock document')
    shot("default")
    for label in ("-1 h",) * 8:
        click(label)
    wait('"UTC-08:00"')
    wait('"Saved in your Clock document."')
    shot("saved")
    log = home.CONSOLE.read_text(errors="replace")
    assert ": fault:" not in log
    garden("halt")
    home.boot()
    date_and_time()
    wait('"UTC-08:00"')
    wait('"Saved in your Clock document."')
    shot("rebooted")
    click("UTC")
    wait('"UTC\\+00:00"')
    print("Home kept the Clock document's offset across a reboot")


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
