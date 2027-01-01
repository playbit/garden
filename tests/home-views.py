#!/usr/bin/env python3
"""Start a branch of a project in Home, and work on both versions at once.

Home gets the root of one real project from tests/fixtures/home_views.g. The
scenario starts, renames and closes branches in Home. It opens Sketch and the text editor through pointer, keyboard and Garden's own
clipboard, over three boots of one store:

  1  A branch starts from the work on screen. Both versions run at once and
     keep separate work. A slow open keeps the version it was asked in. Two
     aliases share one drawing. Links are copied and opened. Another person's
     save shows without a click.
  2  Both versions come back with their own saves. A drawing is closed and
     opened again.
  3  The branch is closed and another takes its first name. The old link
     opens nothing, and an open that outlives its branch shows nothing.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from importlib import import_module
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

from desktop.recovery import select_window
from edr import png_rows

home = import_module("home-drawings")
ROOT, BUILD = home.ROOT, home.BUILD
garden, wait, click, canvas, canvases, stroke = home.garden, home.wait, home.click, home.canvas, home.canvases, home.stroke

CODES = {c: (n, False) for row, first in (("qwertyuiop", 16), ("asdfghjkl", 30), ("zxcvbnm", 44), ("1234567890", 2))
         for n, c in enumerate(row, first)}
CODES.update({c.upper(): (n, True) for c, (n, _) in list(CODES.items()) if c.isalpha()})
CODES.update({":": (39, True), "/": (53, False), "\n": (28, False), " ": (57, False)})


def keys(text):
    events = []
    for c in text:
        code, shift = CODES[c]
        events += ["key 42 down"] * shift + [f"key {code} down", f"key {code} up"] + ["key 42 up"] * shift
    # A hello may carry a bounded number of records.
    for i in range(0, len(events), 32):
        garden("input", *events[i:i + 32])


def command(code):
    garden("input", "key 125 down", f"key {code} down", f"key {code} up", "key 125 up")


def build(tmp):
    """Only this launcher knows the fixture. Home itself is unchanged.
    tools/programs.py leaves a program that is already of its source."""
    tree = tmp / "src"
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
    fixture = (ROOT / "tests/fixtures/branch_identity.g").read_text()
    # Home opens windows. The headless fixture uses Sketch's other entry.
    (tree / "tests/branch_identity.g").write_text(
        fixture.replace("sourceof sketch.open_file", "sourceof sketch.window.main"))
    for name in ("home_views", "home_projects", "home_agents", "home_review", "home_apart", "home_hosted", "fs-store/fs_prefix_fork",
                  "fs-store/fs_branch_offline", "fs-store/fs_project_branches", "fs-store/fs_branch_merge"):
        shutil.copyfile(ROOT / f"tests/fixtures/{name}.g", tree / f"tests/{Path(name).name}.g")
    kept = BUILD / "home-views-bin"
    kept.mkdir(exist_ok=True)

    def compile(*names):
        subprocess.run([sys.executable, "-B", "tools/programs.py", "--build", kept, "--inputs", BUILD / "native",
                        "--tree", tree, *(f"tests.{name}={name}.bin" for name in names)], cwd=ROOT, check=True)
        return [str((kept / (name + ".bin")).relative_to(ROOT)) for name in names]

    return compile


def prepare(tmp):
    """Have Sketch already, as on a desktop where someone has drawn before."""
    garden("boot", "offscreen=1", "network=0", "service=0", "gateway=0", "source=1",
           "_build/apps/gateway.g.bin", "_build/apps/source.bin")
    garden("src", "import", tmp / "src")
    garden("halt")
    home.boot()
    wait('"New Drawing[.]{3}"')
    home.name("New Drawing", "Sketchpad")
    canvases()
    garden("halt")


def outline(*names):
    """Select rows in the outline, in its order from the top."""
    select_window(garden, "My Garden")
    for name in names:
        click(name, first=True)
        time.sleep(.3)


def show(version, name):
    """Select a file of one version. Its page names both."""
    outline(version)
    # The page lists its files after the outline. Draft's answer is late.
    wait(f'"Cove   /   {version}"[\\s\\S]*"Second"')
    click(name)
    wait(f'"Cove   /   {version}"[\\s\\S]*"Status"')


def ink():
    """The active drawing's pixels without its frame."""
    _, x, y = canvas()
    # A pointer over the paper is part of the picture.
    garden("input", "move 1275 795")
    time.sleep(.4)
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "canvas.png"
        garden("shot", "-f", path)
        rows, pitch = png_rows(path)
        return b"".join(rows[j * pitch + 1 + 3 * x:][:3 * 512] for j in range(y, y + 512))


def paste(text=None):
    """Put a link in the project's link field: from the clipboard or typed."""
    outline("Cove")
    click("Open Link...")
    wait('"Open a link to a file"')
    if text is None:
        command(47)
        text = wait(r'"(garden:1/[^"]+)"').group(1)
    else:
        keys(text)
        wait('"' + re.escape(text) + '"')
    keys("\n")
    return text


def note(version, text):
    select_window(garden, f"Note   ·   {version}")
    wait(f'"{text}"')


def talk(version):
    """Open the conversation of a version from its page."""
    outline(version)
    wait(f'"Cove   /   {version}"[\\s\\S]*"(No messages yet|1 message|\\d+ messages)"')
    click("Conversation")
    wait('"Message"|"This branch is closed[^"]*"')


def write(text):
    click("Write about this branch...")
    keys(text)
    wait(f'"{text}"')


def start(source, name, project="Cove"):
    """Start a branch from a version's own page."""
    outline(source)
    wait(f'"{project}   /   {source}"[\\s\\S]*"New Branch..."')
    click("New Branch...")
    wait('"New branch from what is saved here"')
    keys(name + "\n")
    wait(f'"{project}   /   {name}"[\\s\\S]*"Everyone who has this project can see what is saved here."')


def first(shot):
    # A project without a save has one branch, once it answers.
    outline("File Systems")
    wait('"Blank"')
    home.wait_console("views: refused the first look")
    outline("Blank")
    wait('"Main"')
    outline("File Systems", "Cove")
    wait('"Main"')
    shot("project")
    outline("Main")
    wait('"Cove   /   Main"[\\s\\S]*"Second"')
    shot("branch")
    start("Main", "Draft")
    # The last answer is Draft's, so a name that is taken says so.
    outline("Main")
    click("New Branch...")
    keys("Draft\n\n")
    wait('"That name is already taken."')
    click("Cancel")
    click("New Branch...")
    keys("Main/Hidden\n")
    wait('"Use one name of at most 64 bytes, without a slash."')
    click("Cancel")
    show("Main", "Cove")
    click("Open")
    wait('"Cove   ·   Main"')
    main_view = canvas()[0]
    blank = ink()

    # Draft answers a second late. Home holds the selection meanwhile.
    show("Draft", "First")
    click("Open")
    click("Main", first=True)
    wait('"Cove   ·   Draft"')
    draft_view = canvas()[0]
    assert draft_view != main_view and canvases() == {main_view, draft_view}
    assert ink() == blank
    assert '"Cove   /   Draft"' in garden("tree")
    show("Draft", "Second")
    click("Open")
    time.sleep(4)
    assert canvases() == {main_view, draft_view} and canvas()[0] == draft_view
    print("Main and Draft have two drawings, Draft's two aliases share one", flush=True)

    stroke((60, 60), (200, 220), (400, 120))
    drawn = ink()
    assert drawn != blank
    shot("draft")
    select_window(garden, "Cove   ·   Main")
    assert canvas()[0] == main_view and ink() == blank
    shot("main")

    # An exact revision has a picture and no program.
    show("Main", "Cove")
    click("Copy Revision Link")
    pinned = paste()
    assert pinned.startswith("garden:1/revision/")
    wait('"This revision never changes."')
    wait(r'visible \d+,\d+ 360x360 image')
    assert '"Copy Branch Link"' not in garden("tree")
    assert canvases() == {main_view, draft_view}
    shot("revision")

    # Two editors hold unsaved text for one file number.
    for version, letter in (("Main", "m"), ("Draft", "d")):
        show(version, "Note")
        click("Open")
        wait(f'"Note   ·   {version}"[\\s\\S]*"seed"')
        time.sleep(.3)
        keys(letter)
        wait(f'"seed{letter}"')
    note("Main", "seedm")
    command(31)
    wait('"Saved"')
    note("Draft", "seedd")
    show("Draft", "Note")
    click("Copy Branch Link")
    link = paste()
    assert re.match(r"garden:1/branch/\d+/\d+/", link)
    time.sleep(3)
    # The link found the open editor and its unsaved text.
    assert garden("tree").count('"seedd"') == 1
    note("Draft", "seedd")
    command(31)
    wait('"Saved"')
    shot("notes")
    paste("garden:1/branch/999/3/" + link.rpartition("/")[2])
    wait('"This link leads to nothing you can open[^"]*"')
    shot("refused")
    click("Cancel")
    # The project is asked for a revision it never had. That leaves no row.
    kind, sort, revision, rest = pinned.split("/", 3)
    paste("/".join((kind, sort, "2" + revision[1:], rest)))
    wait('"This link leads to nothing you can open[^"]*"')
    assert len(set(re.findall('"Revision [^"]+"', garden("tree")))) == 1
    click("Cancel")
    paste(link[:-3])
    wait('"This (link leads to nothing|is not a link)[^"]*"')
    click("Cancel")
    print("A branch link reached its open editor, a cut or unknown link nothing", flush=True)

    # What is written on one version never shows on another.
    talk("Main")
    write("not sent")
    talk("Draft")
    assert '"not sent"' not in garden("tree")
    write("make the sky grey")
    keys("\n")
    wait('"You"[\\s\\S]*"make the sky grey"[\\s\\S]*"Write about this branch..."')
    shot("conversation")
    talk("Main")
    wait('"not sent"')
    assert '"make the sky grey"' not in garden("tree")

    # Anna saves on her branch while its page is open.
    start("Main", "Anna")
    wait('"Cove   /   Anna"[\\s\\S]*"Forecast"')
    shot("anna")
    print("Another person's save showed on the open page", flush=True)
    return blank, drawn, link, pinned


def second(blank, drawn, pinned, shot):
    outline("File Systems", "Cove", "Draft")
    # Draft's conversation is read first, and Main is still listed above it.
    wait('"Cove"[\\s\\S]*?"Main"[\\s\\S]*?"Draft"')
    click("Rename...")
    wait('"Rename this branch for everyone"')
    command(30)
    keys("Harbour\n")
    wait('"Cove   /   Harbour"')
    for version, expected, text in (("Main", blank, "seedm"), ("Harbour", drawn, "seedd")):
        show(version, "First")
        click("Open")
        wait(f'"Cove   ·   {version}"')
        assert ink() == expected, version
        show(version, "Note")
        click("Open")
        wait(f'"{text}"')
    # Close the last one, the branch's, and let a cold owner read it again.
    select_window(garden, "Cove   ·   Harbour")
    before = canvases()
    home.close_drawing()
    show("Harbour", "Second")
    click("Open")
    wait('"Cove   ·   Harbour"')
    assert ink() == drawn and len(canvases()) == len(before)
    print("After a restart each version has its own drawing and note", flush=True)

    # Main and the branch both moved on. The project still has what they showed.
    assert '"Revision ' not in garden("tree")
    paste(pinned)
    wait('"This revision never changes."')
    wait(r'visible \d+,\d+ 360x360 image')

    # The branch has another name now, and the conversation gets one too.
    garden("thread", "name", "2", "Evening light")
    garden("thread", "say", "2", "the sky is grey now")
    talk("Harbour")
    wait('"make the sky grey"[\\s\\S]*"the sky is grey now"')
    shot("renamed")
    print("The conversation stayed with its branch when both were renamed", flush=True)


def third(link, shot):
    outline("File Systems", "Cove", "Harbour")
    wait('"Close..."')
    click("Close...")
    wait('"Close this branch for everyone[^"]*"')
    shot("closing")
    click("Close Branch")
    wait('"This branch is closed[^"]*"')
    start("Main", "Draft")
    paste(link)
    wait('"This link leads to nothing you can open[^"]*"')
    click("Cancel")
    talk("Draft")
    wait('"No messages yet[^"]*"')
    talk("Harbour")
    wait('"make the sky grey"[\\s\\S]*"This branch is closed[^"]*"')
    for words in (("say", "2", "still here"), ("name", "2", "Another name")):
        try:
            garden("thread", *words)
        except subprocess.CalledProcessError:
            continue
        raise AssertionError(("an agent wrote after access ended", words))
    shot("kept")
    # The branch closes during the last request of an open.
    show("Draft", "Cove")
    click("Open")
    home.wait_console("views: closed Draft")
    wait('"This branch is closed[^"]*"|"This link leads to nothing[^"]*"')
    time.sleep(2)
    assert not re.search(r'visible \S+ 512x512 image', garden("tree"))
    shot("ended")
    print("A replacement with the same name inherited neither the link nor the conversation", flush=True)


def canceled(shot):
    """The prompt goes while the project makes the branch. Nothing is sent."""
    outline("Cove")
    click("New Conversation...")
    wait('"What do you want to change')
    keys("make rain\n")
    wait('"Waiting for the project..."')
    click("Cancel")
    wait('"Make rain"')
    talk("Make rain")
    wait('"No messages yet[^"]*"[\\s\\S]*"Draft"[\\s\\S]*"make rain"')
    shot("canceled")
    print("A canceled conversation kept its words unsent on the branch that was made", flush=True)


def scenario(shot):
    blank, drawn, link, pinned = first(shot)
    yield
    second(blank, drawn, pinned, shot)
    canceled(shot)
    yield
    third(link, shot)


def run(doc, name, scenario, own=("programs/sketch/window.g.bin",), cells=None):
    """Start Home on one disk, again after every yield of the scenario, which
    can name more words for that boot.
    own names the programs that only this scenario starts, and cells those of
    the fixture beside its launcher."""
    cells = cells or ("home_views.project", name + ".person")
    parser = argparse.ArgumentParser(description=doc, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", type=Path, help="keep screenshots here")
    args = parser.parse_args()
    if args.out:
        args.out.mkdir(parents=True, exist_ok=True)

    def shot(name):
        if args.out:
            garden("shot", "-f", args.out / (name + ".png"))

    # The host's socket paths leave little room in a deep checkout.
    home.NAME = "v" + os.urandom(2).hex()
    home.CONSOLE = BUILD / (home.NAME + ".console")
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="views-") as tmp, tempfile.TemporaryDirectory() as profile:
        compile = build(Path(tmp))
        os.environ["GARDEN_PROFILE"] = profile
        disk = Path(profile) / "disk.img"
        with disk.open("xb") as f:
            f.truncate(1 << 30)
        store = BUILD / (home.NAME + ".store.img")
        store.symlink_to(disk)
        try:
            with ThreadPoolExecutor() as pool:
                built = pool.submit(compile, name + ".main", "home_projects.main", "home_agents.main", *cells)
                prepare(Path(tmp))
                launcher, projects, agents, *others = built.result()
            for check, program in (("home_projects", projects), ("home_agents", agents)):
                log = subprocess.run(["./run.sh", "incognito=1", program], cwd=ROOT, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=90).stdout
                assert check + ": ok" in log, log[-2000:]
            programs = ["programs/sys/home/drawings/volume.g.bin", "programs/sys/home/projects.g.bin", *(p.removeprefix("_build/") for p in others),
                        "programs/sys/home/launch/starter.g.bin", "programs/sys/text_editor.g.bin", *own]
            preload = [f"prog{i}=/garden/_build/{p}" for i, p in enumerate(programs)]
            home.boot(launcher, *preload)
            wait('"My Garden"')
            for words in scenario(shot):
                garden("halt")
                home.boot(launcher, *preload, *(words or ()))
                wait('"My Garden"')
            assert ": fault:" not in home.CONSOLE.read_text(errors="replace")
        except BaseException:
            shutil.copyfile(home.CONSOLE, BUILD / (name.replace("_", "-") + ".console"))
            shot("failed")
            raise
        finally:
            subprocess.run([BUILD / "garden", "halt", "-n", home.NAME], cwd=ROOT, stdout=subprocess.DEVNULL, timeout=30)
            store.unlink(missing_ok=True)


if __name__ == "__main__":
    run(__doc__, "home_views", scenario)
