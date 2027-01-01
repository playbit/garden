#!/usr/bin/env python3
"""A person runs a test on a hosted worker from Home and keeps its result.

Home is unchanged. tests/fixtures/home_hosted.g starts it with an account and
a hosting service in memory, so nothing leaves the Mac and nothing is charged.
One boot finds the button and has an agent press it, which Home ignores. The
next replays a person's presses (tests/home-agents.py), one for each run:

  1  The answer to the launch is lost. The program runs once and exits with 0.
  2  Nobody can say how the program ended.
  3  The account has all the workers it may.

Then another person signs in, then nobody, and then the first one again. The
last boot builds the test that it puts into the worker."""
from importlib import import_module
import re

views = import_module("home-views")
home, garden, wait, click = views.home, views.garden, views.wait, views.click
# Milliseconds from Bedrock's start. A run is over well before the next press.
PRESS, GAP = 24000, 15000
IGNORED = "home: only a person can press Run Test"
SAVED = r'"Saved as (test-result-\w{8}\.txt)"'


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


def main():
    """Put the imported source on main, as an installed Garden has it."""
    garden("boot", "offscreen=1", "network=0", "service=0", "gateway=0", "source=1",
           "_build/apps/gateway.g.bin", "_build/apps/source.bin")
    session, ref, base = garden("src", "sessions").split()[:3]
    assert (session, ref) == ("mirror", "main")
    garden("src", "merge", "upstream", base)
    garden("src", "abort", "mirror")
    garden("halt")


def scenario(shot):
    home.wait_console("hosted: Anna is signed in")
    views.outline("Instances")
    wait('"Run tests on Playbit"')
    shot("instances")
    page()
    # What one press agrees to, and the worker of another Garden.
    shows("anna@example.com", "Small, 1 CPU and 256 MB", "10 minutes", "Cove", "Started by another Garden")
    at = place("Run Test")
    garden("input", f"move {at[0]} {at[1]}", "down left", "up left")
    home.wait_console(IGNORED)
    hides("Asking for a worker", "The worker is starting")
    shot("offer")
    print("An agent's press starts nothing", flush=True)

    x, y = at
    script = views.BUILD / (home.NAME + ".input")
    script.write_text("".join(f"{PRESS + GAP * n + 100 * i} {event}\n" for n in range(3)
                              for i, event in enumerate([f"move {x} {y}", "down left", "up left"])))
    try:
        yield [f"input={script.relative_to(views.ROOT)}"]
        person(at, shot)
    finally:
        script.unlink()
    # The same with a program that Source builds here.
    garden("halt")
    main()
    home.boot(str((views.BUILD / "home-views-bin/home_hosted.built.bin").relative_to(views.ROOT)))
    page()
    home.wait_console("hosted: built ")
    shows("Ended with code 0", "It was not compared with its source.", "What it wrote is lost.")
    hides("hello from a worker", "It wrote nothing.", "Passed")
    shot("lost")
    print("Home built the test at main's root and put it into the worker", flush=True)
    home.wait_console("hosted: compared")
    shows("Printed something else", "It ended with code 0, but its source says", "hello from a worker")
    hides("Ended with code 0", "Passed")
    shot("other-words")
    print("An exit with 0 is no pass when the test wrote something else", flush=True)


def person(at, shot):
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
    hides("Failed", "No worker", "Ended with code 0", "Passed")
    shot("unknown")
    home.wait_console("hosted: third over")
    shows("No worker", "This account has all the workers it may have at once or in a day.")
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


if __name__ == "__main__":
    views.run(__doc__, "home_hosted", scenario, own=(), cells=("home_views.project", "home_hosted.built"))
    print("home-hosted: ok")
