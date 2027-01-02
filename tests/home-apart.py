#!/usr/bin/env python3
"""Settle what twelve computers saved apart, in the real Home.

The project Harbour has the branches Anna, Ben and Summer. Two computers
changed the same files on Anna while apart. A third had changed two of those
files too, and its saves arrive while Home shows the first two. A fourth saved
on Summer, which is closed here before that save arrives. Four changed one
file on Ben, and the save of a fifth arrives while Home shows it. The last
four saved apart on Main.

    python3 tests/home-apart.py --out _build/home-apart
"""
from importlib import import_module
import os
import re
import time
from types import SimpleNamespace

from desktop import recovery

views = import_module("home-views")
agents = import_module("home-agents")
home, garden, wait, click, keys, outline = views.home, views.garden, views.wait, views.click, views.keys, views.outline
select_window = views.select_window

FILES = ("Cove", "docs/plan.txt", "notes.txt", "pair.txt", "stamp.bin")


def page(version, name):
    """Open one file from its version's page, through the list of files with
    several versions."""
    outline(version)
    wait(f'"Harbour   /   {version}"[\\s\\S]*"(?:These files have|One file has) more than one version"[\\s\\S]*"{name}"')
    click(name)
    wait(f'"Harbour   /   {version}"[\\s\\S]*"\\d versions of this file"')


def from_top(*names):
    """Select rows of an outline that is longer than its window."""
    garden("input", "move 150 400", "wheel 0 2400")
    time.sleep(.3)
    outline(*names)


def page_of(version, name):
    outline(version)
    wait(f'"Harbour   /   {version}"[\\s\\S]*"{name}"')
    click(name)
    wait(f'"Harbour   /   {version}"[\\s\\S]*"Status"')


def edit(name, version, text):
    click("Open")
    wait(f'"{name}   ·   {version}"[\\s\\S]*"Saved"')
    keys(text)
    wait('"Unsaved changes"')
    views.command(31)
    wait('"Saved"')
    select_window(garden, "My Garden")


def press(label, beside):
    """Press a version's button: the nearest one above the text beside, in its
    column."""
    box = r'glyph-run at [^\n]*? visible ([\d.]+),([\d.]+) [\d.]+x[\d.]+ color \w+ "'
    tree = wait(box + re.escape(beside)).string
    x, below = max((float(a), float(b)) for a, b in re.findall(box + re.escape(beside), tree))
    hits = [(float(a), float(b)) for a, b in re.findall(box + re.escape(label) + '"', tree)]
    left, y = min(hits, key=lambda at: (round(abs(at[0] - x) / 100), at[1] > below, abs(at[1] - below)))
    home.tap(round(left + 20), round(y + 6))


def scenario(shot):
    outline("File Systems", "Harbour", "Anna")
    wait('"These files have more than one version"')
    tree = garden("tree")
    for name in FILES:
        assert f'"{name}"' in tree, name
    # Two people saved the same bytes in same.txt, which leaves one version.
    listed = tree.partition("more than one version")[2].partition("Someone has to settle")[0]
    assert '"The next save here, in any file, joins' in listed, listed
    assert '"same.txt"' not in listed and '"Try It"' not in tree
    shot("branch")

    # A review stops at the first of them and leads there.
    click("Review Changes...")
    wait('"Show File"', timeout=60)
    shot("stopped")
    click("Show File")
    wait('"\\d versions of this file"')
    print("A review led to the file that stopped it", flush=True)

    page("Anna", "notes.txt")
    tree = garden("tree")
    for text in ("Meet at the bridge", "Bring a map", "Meet at the harbour", "Bring rope"):
        assert f'"{text}"' in tree, text
    assert re.search('takes the place[\\s\\S]*for everyone who has this[\\s\\S]*project[.]"', tree)
    assert '"Open"' not in tree and tree.count('"Keep This..."') == tree.count('"Edit This..."') == 2
    shot("two")

    # An agent waits for a person to settle a file, and not for equal bytes.
    outline("Anna")
    click("Conversation")
    views.write("please look")
    keys("\n")
    outline("Anna")
    wait('"Stop Agents"')
    shot("agents")
    agent = agents.Agent(SimpleNamespace(name=home.NAME, profile=os.environ["GARDEN_PROFILE"]))
    thread = next(t["number"] for t in agent("threads")["threads"] if t["origin"] == "Anna")
    agent.refused("the file's page in Home shows every version", "thread_file", thread=thread, path="notes.txt")
    assert agent("thread_file", thread=thread, path="same.txt")["text"] == "agreed\n"
    print("An agent was told that a person has to settle the file", flush=True)
    page("Anna", "notes.txt")

    # A save arrives after the person chose from what was on screen, in the
    # editor and on the page.
    press("Keep This...", "Meet at the bridge")
    wait('"Keep the marked version[?]"')
    shot("keep")
    click("Cancel")
    press("Edit This...", "Meet at the harbour")
    wait('"notes.txt   ·   Anna"[\\s\\S]*"Not saved yet[^"]*"')
    wait('"Bring rope"')
    shot("editor")
    views.start("Main", "Cleo", "Harbour")
    page("Anna", "notes.txt")
    press("Keep This...", "Meet at the bridge")
    wait('"Keep the marked version[?]"')
    assert "the third computer is back" not in home.CONSOLE.read_text(errors="replace")
    home.wait_console("apart: the third computer is back")
    wait('"3 versions of this file"')
    click("Keep Version")
    wait('"3 versions of this file"[\\s\\S]*"Another save of this file arrived first')
    assert '"Keep the marked version?"' not in garden("tree")
    shot("refused-keep")
    select_window(garden, "notes.txt   ·   Anna")
    wait('"People saved this file apart[^"]*"')
    time.sleep(.3)
    keys("and a kite")
    views.command(31)
    time.sleep(1)
    wait('"People saved this file apart[^"]*"')
    shot("refused")
    select_window(garden, "My Garden")
    page("Anna", "notes.txt")
    wait('"3 versions of this file"')
    assert '"Meet at the lighthouse"' in garden("tree")
    # The first and the last of three saves are equal here, and the one
    # between them is not.
    agent.refused("the file's page in Home shows every version", "thread_file", thread=thread, path="pair.txt")
    shot("three")
    print("A save that arrived meanwhile stopped the older choice and showed", flush=True)

    # The draft stays until the person says so, and then it settles all three.
    press("Edit This...", "Meet at the lighthouse")
    wait('"The version you chose in Home"[\\s\\S]*"Meet at the lighthouse"')
    shot("draft")
    click("Keep draft")
    wait('"Not saved yet[^"]*"')
    views.command(31)
    wait('"Saved"')
    select_window(garden, "My Garden")
    wait('"Harbour   /   Anna"[\\s\\S]*"Open"')
    # The page reads the file again just after its row has changed.
    recovery.wait(lambda: "versions of this file" not in garden("tree"), "the settled file's page")
    assert '"Another save of this file' not in garden("tree")
    print("One save from the editor settled three versions", flush=True)

    # The other files still wait, though the branch has one last save again.
    # Its program names the plan, so a run stops there.
    outline("Anna")
    wait('"docs/plan.txt"')
    click("Try It")
    wait('"docs/plan.txt: This file has more than one version[^"]*"[\\s\\S]*"Show File"', timeout=60)
    shot("run")
    page("Anna", "stamp.bin")
    wait('"This is no text, and Home cannot')
    shot("binary")
    # Two versions of one size differ in the name that their contents give them.
    names = set(re.findall('"6 bytes, contents (\\w+)"', garden("tree")))
    assert len(names) == 2, names
    click("Keep This...", first=True)
    click("Keep Version")
    wait('"Harbour   /   Anna"[\\s\\S]*"Open"')
    page("Anna", "pair.txt")
    press("Keep This...", "odd")
    click("Keep Version")
    wait('"Harbour   /   Anna"[\\s\\S]*"Open"')
    assert agent("thread_file", thread=thread, path="pair.txt")["text"] == "odd\n"

    # One version is in the editor when the other is kept. The editor has a
    # draft then, beside an ordinary newer file.
    page("Anna", "docs/plan.txt")
    press("Edit This...", "Paint the boat")
    wait('"plan.txt   ·   Anna"[\\s\\S]*"Not saved yet[^"]*"')
    select_window(garden, "My Garden")
    page("Anna", "docs/plan.txt")
    press("Keep This...", "Paint the shed")
    click("Keep Version")
    wait('"Harbour   /   Anna"[\\s\\S]*"Open"')
    click("Open")
    wait('"Newer file"[\\s\\S]*"Paint the shed, and then the roof"')
    click("Discard draft")
    wait('"plan.txt   ·   Anna"[\\s\\S]*"Paint the shed, and then the roof"[\\s\\S]*"Saved"')
    assert '"Paint the boat"' not in garden("tree")
    shot("kept")
    select_window(garden, "My Garden")
    outline("Anna")
    wait('"One file has more than one version"[\\s\\S]*"Cove"')
    click("Try It")
    wait('"This version has no program that opens a window."', timeout=60)
    assert '"One file has more than one version"' in garden("tree")
    print("A run stopped at the file that it needs, and not at the one that it does not", flush=True)
    page("Anna", "Cove")
    shot("drawings")
    click("Look at It", first=True)
    wait('"This revision never changes."')
    click("Preview")
    wait(r'visible \d+,\d+ 360x360 image')
    shot("look")
    page("Anna", "Cove")
    click("Keep This...", first=True)
    click("Keep Version")
    wait('"Harbour   /   Anna"[\\s\\S]*"Open"')
    print("Every kind of file was settled by keeping one version", flush=True)
    assert agent("thread_file", thread=thread, path="notes.txt")["text"].endswith("and a kite")
    agent.end()

    # Home shows the last run alone, so another branch's takes the answer
    # from Anna's page.
    ran = '"This version has no program that opens a window."'
    outline("Summer")
    wait('"Harbour   /   Summer"[\\s\\S]*"Try It"')
    click("Try It")
    wait('"Harbour   /   Summer"[\\s\\S]*' + ran, timeout=60)
    outline("Anna")
    time.sleep(3)
    tree = garden("tree")
    assert '"Several versions"' not in tree and ran not in tree
    click("Try It")
    wait(ran, timeout=60)
    assert '"Show File"' not in garden("tree")
    shot("runs")
    click("Review Changes...")
    wait('"Harbour   /   Review of Anna"[\\s\\S]*"(?:Nothing here needs an answer|\\d+ questions are open|One question is open|Every question is answered)[^"]*"', timeout=60)
    shot("review")
    print("The settled branch was read for a run and reviewed", flush=True)

    # More were made apart on Ben than one revision can join.
    outline("Ben")
    wait('"More saves were made apart in Ben than a review can join[^"]*"')
    assert '"Review Changes..."' not in garden("tree")
    shot("crowded")
    views.start("Main", "Dora", "Harbour")
    page("Ben", "crowd.txt")
    tree = garden("tree")
    assert '"4 versions of this file"' in tree and tree.count('"Keep This..."') == 4
    assert "the eighth computer is back" not in home.CONSOLE.read_text(errors="replace")
    home.wait_console("apart: the eighth computer is back")
    wait('"More than 4 versions of this file"')
    assert '"Keep This..."' not in garden("tree")
    shot("many")
    # Any save joins them, and the file still has all of its versions.
    page_of("Ben", "notes.txt")
    edit("notes.txt", "Ben", "Today: ")
    outline("Ben")
    wait('"Review Changes..."')
    assert "than a review can join" not in garden("tree")
    click("crowd.txt")
    wait('"More than 4 versions of this file"')
    outline("Ben")
    click("Close...")
    wait('"Close this branch for everyone[?]"')
    click("Close Branch")
    wait('"This branch is closed')
    outline("Ben")
    click("crowd.txt")
    wait('"Harbour   /   Ben"[\\s\\S]*"Status"')
    assert "versions of this file" not in garden("tree")
    shot("closed-file")
    print("A file with too many versions is shown and not settled", flush=True)

    # The fourth computer never heard that Summer is closed.
    outline("Summer")
    click("Close...")
    wait('"Close this branch for everyone[?]"')
    click("Close Branch")
    wait('"This branch is closed')
    home.wait_console("apart: the fourth computer is back")
    garden("input", "move 150 400", "wheel 0 2400")
    outline("Harbour")
    wait('"Summer was closed[^"]*"')
    shot("late")
    yield

    outline("File Systems")
    wait('"Late saves"')
    outline("Harbour")
    wait('"A branch was closed[\\s\\S]*?only[\\s\\S]*?[ "]\\d+\\."')
    shot("late-again")
    # The page's own button comes after the outline and before no other.
    click("New Branch...")
    wait('"New branch from what is saved here"')
    shot("from-late")
    keys("Swims\n")
    wait('"Harbour   /   Swims"[\\s\\S]*"notes.txt"')
    click("notes.txt")
    wait('"Status"')
    click("Open")
    wait('"Swim at noon"')
    shot("swims")
    select_window(garden, "My Garden")
    outline("Harbour")
    time.sleep(3)
    assert '"A branch was closed' not in garden("tree")
    outline("File Systems")
    assert '"Late saves"' not in garden("tree")
    shot("gone")
    yield

    outline("File Systems", "Harbour")
    wait('"Swims"')
    time.sleep(3)
    assert '"A branch was closed' not in garden("tree")
    outline("Anna")
    wait('"notes.txt"')
    time.sleep(1)
    assert '"Several versions"' not in garden("tree")
    print("Late saves of a closed branch have a branch, and nothing asks again after a restart", flush=True)

    # Now Main itself has more than one revision can join. That says nothing
    # about what Main has of a branch, and no branch can be reviewed.
    wait('"Main does not have the latest saves from here[.]"[\\s\\S]*"Review Changes..."')
    # A review with an open question is on screen when that happens.
    from_top("Harbour")
    page_of("Main", "notes.txt")
    edit("notes.txt", "Main", "Today: ")
    from_top("Anna", "Review of Anna")
    wait('"Questions"[\\s\\S]*"Keep Result"', timeout=60)
    shot("question")
    views.start("Main", "Edda", "Harbour")
    home.wait_console("apart: the last four computers are back")
    from_top("Main")
    wait('"More saves were made apart in Main than a review can join[^"]*"')
    assert '"Review Changes..."' not in garden("tree")
    from_top("Anna")
    wait('"More saves were made apart in Main than a review can join[^"]*"')
    tree = garden("tree")
    assert '"Review Changes..."' not in tree and "have the latest saves" not in tree
    shot("crowded-main")
    click("Conversation")
    wait('"More saves were made apart in Main than a review can join[^"]*"[\\s\\S]*"Write about this branch...')
    assert '"Review Changes..."' not in garden("tree")
    from_top("Review of Anna")
    wait('"More saves were made apart in Main than a review can join[^"]*"[\\s\\S]*"Questions"')
    tree = garden("tree")
    assert not re.search('"(?:Keep Result|Use Main|Compare Again|Try Again|Apply Changes)"', tree)
    shot("crowded-review")
    from_top("Harbour")
    page_of("Main", "notes.txt")
    edit("notes.txt", "Main", "Now ")
    from_top("Review of Anna")
    click("Compare Again")
    wait('"Questions"[\\s\\S]*"Keep Result"', timeout=60)
    assert "than a review can join" not in garden("tree")
    from_top("Anna")
    wait('"Main does not have the latest saves from here[.]"[\\s\\S]*"Review Changes..."')
    assert "than a review can join" not in garden("tree")
    print("One save in Main joined what four others saved there", flush=True)


if __name__ == "__main__":
    views.run(__doc__, "home_apart", scenario,
              ("programs/sketch/window.g.bin", "programs/sys/home/review/worker.g.bin", "programs/sys/home/versions/worker.g.bin"),
              ("home_apart.project",))
