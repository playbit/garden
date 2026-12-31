#!/usr/bin/env python3
"""A person runs a test on a hosted worker from Home and keeps its result.

Home is unchanged. tests/fixtures/home_hosted.g starts it with an account and
a hosting service in memory, so nothing leaves the Mac and nothing is charged.
One boot finds the button and has an agent press it, which Home ignores. The
next replays a person's presses (tests/home-agents.py), one for each run:

  1  The answer to the launch is lost. The program runs once and passes.
  2  Nobody can say how the program ended.
  3  The account has all the workers it may.

Then another person signs in, then nobody, and then the first one again."""
import argparse
from importlib import import_module
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import uuid

views = import_module("home-views")
home, garden, wait, click = views.home, views.garden, views.wait, views.click
ROOT, BUILD = views.ROOT, views.BUILD
# A socket's path has little room in a worktree.
home.NAME = "h" + uuid.uuid4().hex[:5]
home.CONSOLE = BUILD / (home.NAME + ".console")
# Milliseconds from Bedrock's start. A run is over well before the next press.
PRESS, GAP = 14000, 14000
IGNORED = "home: only a person can press Run Test"
SAVED = r'"Saved as (test-result-\w{8}\.txt)"'


def build(tmp):
    tree = tmp / "src"
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
    shutil.copyfile(ROOT / "tests/fixtures/home_hosted.g", tree / "tests/home_hosted.g")
    kept = BUILD / "home-hosted-bin"
    kept.mkdir(exist_ok=True)
    subprocess.run([sys.executable, "-B", "tools/programs.py", "--build", kept, "--inputs", BUILD / "native",
                    "--tree", tree, "tests.home_hosted.main=home_hosted.bin"], cwd=ROOT, check=True)
    # The launcher starts the project as a program of its own.
    garden("boot", "offscreen=1", "network=0", "service=0", "gateway=0", "source=1",
           "_build/apps/gateway.g.bin", "_build/apps/source.bin")
    garden("src", "import", tree)
    garden("halt")
    return str((kept / "home_hosted.bin").relative_to(ROOT))


def texts():
    return re.findall(r'color \w+ "((?:[^"\\]|\\.)*)"', garden("tree"))


def page():
    views.outline("Instances")
    wait('"Run tests on Playbit"')
    click("Playbit Workers", first=True)
    wait('"At most"')


def place(label):
    x, y, w, h = map(float, wait(r'glyph-run at [^\n]*? visible ([\d.]+),([\d.]+) ([\d.]+)x([\d.]+) color \w+ "'
                                 + re.escape(label) + '"').groups())
    return round(x + w / 2), round(y + h / 2)


def shows(*words):
    for word in words:
        wait('"' + re.escape(word))


def hides(*words):
    seen = "\n".join(texts())
    for word in words:
        assert word not in seen, (word, seen)


def run(shot):
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        launcher = build(Path(tmp))
    home.boot(launcher)
    home.wait_console("hosted: Anna is signed in")
    views.outline("Instances")
    wait('"Run tests on Playbit"')
    shot("instances")
    page()
    # What one press agrees to, and the worker of another Garden.
    shows("anna@example.com", "Small, 1 CPU and 512 MB", "10 minutes", "Cove", "Started by another Garden")
    at = place("Run Test")
    garden("input", f"move {at[0]} {at[1]}", "down left", "up left")
    home.wait_console(IGNORED)
    hides("Asking for a worker", "The worker is starting")
    shot("offer")
    garden("halt")
    print("An agent's press starts nothing", flush=True)

    script = BUILD / (home.NAME + ".input")
    x, y = at
    script.write_text("".join(f"{PRESS + GAP * n + 100 * i} {event}\n" for n in range(3)
                              for i, event in enumerate([f"move {x} {y}", "down left", "up left"])))
    try:
        home.boot(launcher, f"input={script.relative_to(ROOT)}")
        home.wait_console("hosted: Anna is signed in")
        page()
        assert place("Run Test") == at, "the button is not where the person will press"
        home.wait_console("hosted: running")
        shows("The test is running...", "Started here")
        shot("running")
        shows("Passed", "hello from a worker")
        wait(SAVED)
        wait(r'"[\d.]+ CPU-seconds, [\d.]+ GB-seconds"')
        shot("passed")
        print("A lost answer runs the test once, and its result is in the project", flush=True)
        home.wait_console("hosted: second over")
        shows("Outcome unknown", "The test may have run.")
        hides("Failed", "No worker", "Passed")
        shot("unknown")
        home.wait_console("hosted: third over")
        shows("No worker", "This account already has as many workers as it may.")
        hides("Outcome unknown", "Failed")
        shot("quota")
        print("An unknown outcome and a refusal do not look the same", flush=True)
        home.wait_console("hosted: Ben is signed in")
        shows("ben@example.com", "This account has none.")
        hides("anna@example.com", "No worker", "Started")
        shot("other")
        home.wait_console("hosted: signed out")
        shows("Sign in to run a test")
        hides("ben@example.com", "Run Test")
        home.wait_console("hosted: Anna is back")
        shows("anna@example.com", "No worker", "Started by another Garden")
        print("Each account sees its own", flush=True)
        views.outline("File Systems", "Cove", "Main")
        wait(r'"test-result-\w{8}\.txt"')
        shot("project")
        garden("halt")
    finally:
        script.unlink(missing_ok=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--shots", type=Path, help="keep pictures here")
    args = ap.parse_args()
    if args.shots:
        args.shots.mkdir(parents=True, exist_ok=True)

    def shot(name):
        if args.shots:
            garden("shot", "-f", args.shots.resolve() / (name + ".png"))

    try:
        run(shot)
    finally:
        log = home.CONSOLE.read_text(errors="replace") if home.CONSOLE.exists() else ""
        subprocess.run([BUILD / "garden", "halt", "-n", home.NAME], cwd=ROOT, capture_output=True)
        if ": fault" in log:
            print(log[-3000:])
    print("home-hosted: ok")


if __name__ == "__main__":
    main()
