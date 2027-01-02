#!/usr/bin/env python3
"""A person has a test of a project version run on a hosted worker.

tests/fixtures/home_sending.g stands for the agent that saves and tests, for
the person's presses and, in memory, for the hosting service. Nothing leaves the
Mac. Each run here has a run there, and both rows have to say the same. Then
the service loses answers, outputs and outcomes, and the account changes. An
agent's press on the page sends nothing."""
from importlib import import_module

hosted = import_module("home-hosted")
views, home, garden = hosted.views, hosted.home, hosted.garden


def scenario(shot):
    garden("halt")
    hosted.main()
    home.boot(str((views.BUILD / "home-views-bin/home_sending.built.bin").relative_to(views.ROOT)))
    views.outline("Instances")
    hosted.click("Playbit Workers", first=True)
    home.wait_console("sending: the branch has its tests", 60)
    home.wait_console("sending: unfit", 240)
    hosted.shows("This test cannot run on a worker. Nothing was sent.", "source: tests.pair.main needs artwork, other programs or a")
    shot("unfit")
    hosted.click("Back")
    home.wait_console("sending: offered", 60)
    hosted.shows("tests.greeting.main", "Cove, Evening, version ", "anna@example.com", "The source and the rest of the project",
                 "Small, 1 CPU and 256 MB", "10 minutes", "600 CPU-seconds, 150 GB-seconds", "Playbit records what it used. Nothing is charged.")
    hosted.wait(r'"\d+ KB: the built program and its name"')
    shot("offer")
    at = hosted.place("Send and Run")
    garden("input", f"move {at[0]} {at[1]}", "down left", "up left")
    home.wait_console("home: only a person can press Send and Run")
    hosted.shows("Send and Run")
    hosted.click("Cancel")
    print("The page says what leaves and what it uses, and an agent's press sends nothing", flush=True)
    home.wait_console("sending: running", 60)
    hosted.shows("The test is running...")
    shot("running")
    views.outline("Settings")
    home.wait_console("sending: done", 60)
    hosted.click("Playbit Workers", first=True)
    hosted.shows("Passed", "Kept with the tests of its branch.")
    shot("passed")
    views.outline("File Systems", "Cove", "Evening")
    hosted.click("tests.greeting.main", first=True)
    hosted.shows("Sent to Playbit as anna@example.com. It used ")
    shot("branch")
    print("\n".join(line for line in home.CONSOLE.read_text(errors="replace").replace("\r", "").splitlines() if line.startswith("sending: ")))
    yield from ()


if __name__ == "__main__":
    views.run(__doc__, "home_sending", scenario, own=(), cells=("home_sending.built",))
    print("home-sending: ok")
