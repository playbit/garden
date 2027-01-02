#!/usr/bin/env python3
"""Review Anna's work into Main in the real Home, by pointer and keyboard.

The project Weather has Main and Anna. Both changed one number and one note.
Ben reviews what Anna has now, resolves one disagreement, quits, reopens the
review, takes in what Main became and finishes. Anna saves again meanwhile,
which the review leaves alone.

    python3 tests/home-review.py --out _build/home-review
"""
from importlib import import_module
import re
import time

views = import_module("home-views")
home, garden, wait, click, keys, outline = views.home, views.garden, views.wait, views.click, views.keys, views.outline
select_window = views.select_window

RESULT = "Review of Anna"


def review():
    """Open the review from Anna's page. The outline cuts its name short."""
    outline("Anna")
    name = wait(f'"Weather   /   Anna"[\\s\\S]*"({RESULT})"').group(1)
    click(name)
    wait(f'"Weather   /   {name}"')


def edit(name, text):
    """Open one file of the result in the text editor and type at its end."""
    click(name)
    wait('"Status"')
    click("Open")
    wait(f'"{name}   ·   {RESULT}"')
    time.sleep(.3)
    keys(text)
    views.command(31)
    wait('"Saved"')


def scenario(shot):
    outline("File Systems", "Weather")
    wait('"Anna"')
    outline("Anna")
    wait('"Main does not have the latest saves from here."')
    shot("anna")
    # Nobody has written here, and the page still has the review and its state.
    click("Conversation")
    wait('"No messages yet. A conversation here stays[^"]*"')
    click("Review Changes...")
    wait(f'"Weather   /   {RESULT}"[\\s\\S]*"2 questions are open."', timeout=60)
    shot("questions")
    home.wait_console("review: Anna saved again")
    wait('"Anna has newer saves[^"]*"')
    tree = garden("tree")
    assert '"weather.SCALE"' in tree and '"notes.txt"' in tree
    assert re.search('"weather.POLL"[\\s\\S]*"Changed in Main"', tree)
    assert re.search('"weather.trend"[\\s\\S]*"Changed in Anna"', tree)
    shot("newer")
    outline("Anna")
    click("Conversation")
    wait(f'"No messages yet. A conversation here stays[^"]*"[\\s\\S]*"{RESULT}"[\\s\\S]*"Not finished"')
    shot("conversation")
    review()
    # Only Anna changed this one, and Source compares it by its digest.
    click("plan.txt")
    wait('"Before"[\\s\\S]*"Rain"[\\s\\S]*"Rain, then sun"')
    shot("plan")
    click("weather.SCALE")
    print("The review holds what Anna had when it began", flush=True)

    # Ben takes Anna's number. The note gets words that neither of them wrote.
    click("Use Anna")
    wait('"One question is open."', timeout=40)
    shot("answered")
    name = wait(f'"({RESULT})"').group(1)
    yield

    outline("File Systems", "Weather")
    review()
    wait('"One question is open."', timeout=60)
    print("One answer and one question were there after a restart", flush=True)
    edit("notes.txt", "and Anna")
    shot("edited")
    select_window(garden, "My Garden")
    review()
    # The page opens the next question by itself.
    wait('"Questions"[\\s\\S]*"Keep Result"[\\s\\S]*"and Anna"', timeout=40)
    shot("again")
    click("Keep Result")
    wait('"(?:Every question is answered|Nothing here needs an answer)[^"]*"', timeout=40)
    wait('"Apply Changes"')
    shot("ready")
    print("An edited result was judged again", flush=True)

    # Cleo's branch is the sign for somebody else to save in Main.
    views.start("Main", "Cleo", "Weather")
    home.wait_console("review: Main changed")
    review()
    wait('"Main changed since this was compared[^"]*"')
    assert '"Apply Changes"' not in garden("tree")
    shot("stale")
    click("Compare Again")
    wait('"(?:Every question is answered|Nothing here needs an answer)[^"]*"', timeout=60)
    shot("compared")
    click("Apply Changes")
    wait('"Main has this result[^"]*"', timeout=40)
    shot("finished")
    outline("Anna")
    wait('"Main does not have the latest saves from here."')
    wait('"Review Changes..."')
    shot("outstanding")
    outline("Main")
    wait('"Weather   /   Main"[\\s\\S]*"weather.g"')
    click("weather.g")
    wait('"Status"')
    click("Open")
    tree = wait('"const SCALE int = 2"[\\s\\S]*"const POLL int = 15"[\\s\\S]*"fn trend -> int = 1"')
    shot("main")
    print("Main has the result with what it became meanwhile. Anna's newer save is still outstanding", flush=True)

    # Closing the branch leaves the next review of it unfinished.
    select_window(garden, "My Garden")
    outline("Anna")
    click("Review Changes...")
    wait(f'"Weather   /   {RESULT}[^"]*"[\\s\\S]*"(?:Every question is answered|Nothing here needs an answer)[^"]*"', timeout=60)

    # Two that nobody finished are one line, which leads to where both are.
    outline("Anna")
    click("plan.txt")
    wait('"Status"')
    click("Open")
    wait('"plan.txt   ·   Anna"')
    time.sleep(.3)
    keys("Snow ")
    views.command(31)
    wait('"Saved"')
    select_window(garden, "My Garden")
    outline("Anna")
    click("Review Changes...")
    wait(f'"Weather   /   {RESULT}[^"]*"[\\s\\S]*"(?:Every question is answered|Nothing here needs an answer)[^"]*"', timeout=60)
    outline("Anna")
    click("Conversation")
    wait('"2 reviews are not finished"')
    shot("two")
    click("2 reviews are not finished")
    wait('"Weather   /   Anna"[\\s\\S]*"New Branch..."')
    print("Two unfinished reviews were one line that led to the branch", flush=True)
    click("Close...")
    wait('"Close this branch for everyone\\?"')
    click("Close Branch")
    wait('"This branch is closed')
    yield

    outline("File Systems", "Weather")
    # Home never saw this branch open, so it only has the branch's number.
    name = wait('"(Closed branch \\d+)"').group(1)
    outline(name)
    wait('"This branch is closed')
    assert "onversation" not in garden("tree") and "Could not read this folder" not in garden("tree")
    shot("closed-branch")
    click("Review of " + name)
    wait('"(?:Every question is answered|Nothing here needs an answer)[^"]*"', timeout=60)
    click("weather.trend")
    wait('"Before"[\\s\\S]*"fn trend -> int = 1"[\\s\\S]*"fn trend -> int = 2"')
    shot("closed")
    print("A review was still there after its branch was closed and Garden restarted", flush=True)


if __name__ == "__main__":
    views.run(__doc__, "home_review", scenario,
              ("programs/sys/home/review/worker.g.bin", "programs/sys/home/versions/worker.g.bin"))
