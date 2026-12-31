#!/usr/bin/env python3
"""Rewrite a passage in the text editor that Home opened, while the same
model answers a thread of Home's. The model is a script (src/tests/text_editor/
model.g) behind the llm cell's own queue."""
import argparse
from importlib import import_module
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

settings = import_module("home-settings")
from desktop.recovery import caption_menu, show_home
home = settings.home
garden, wait, click, command = home.garden, home.wait, home.click, settings.command
WHOLE = "The thread's answer is whole."


def boot():
    home.boot(llm=["_build/tests/text_editor/model.g.bin"])
    wait('"Your first drawing"')


def type_(text):
    for c in text:
        garden("input", f"key 30 down {ord(c)} {c.encode().hex()}", f"key 30 up {ord(c)}")


def enter():
    garden("input", "key 28 down", "key 28 up")


def write_to_home(text):
    show_home(garden)
    click("Let's make something")
    type_(text)
    wait(f'"{text}"')
    enter()
    wait('"G model: Writing code"')
    # The same keys as show_home's bring the other windows back.
    garden("input", "key 125 down", "key 42 down", "key 33 down", "key 33 up", "key 42 up", "key 125 up")


def open_clock():
    settings.date_and_time()


def ask(what):
    """Select all of the document and ask for a rewrite."""
    command(30, "a")
    click("Rewrite...")
    wait('"Cancel"')
    command(30, "a")
    type_(what)
    wait(f'"{what}"')
    enter()


def refused(what, why):
    ask(what)
    wait(f'"{why}"')
    tree = garden("tree")
    assert f'"{what}"' in tree and '"Replace"' not in tree
    # The instruction has the keys again.
    type_("er")
    wait(f'"{what}er"')
    click("Cancel")
    wait('"Rewrite[.]{3}"')


def beside_a_thread(shot):
    boot()
    write_to_home("tell me")
    open_clock()
    click("-1 h")
    wait('"Saved in your Clock document."')
    click("Edit as Text")
    wait('"offset_minutes = -60"')
    ask("shorter")
    wait('"1 answer ahead"')
    shot("1-queued")
    wait('" *offset_minutes"')
    shot("2-writing")
    wait('"Replace"')
    wait('"offset_minutes = 60"')
    assert WHOLE in garden("thread", "read", "2")
    shot("3-ready")
    print("The editor waited for one answer, then showed its own")

    # The new text goes where the old one was, and its line keeps its end.
    click("Replace")
    wait('"Unsaved changes"')
    assert '"offset_minutes = -60"' not in garden("tree")
    garden("input", "key 106 down", "key 106 up")
    type_("#")
    wait('"#"')
    command(44, "z")
    command(44, "z")
    wait('"offset_minutes = -60"')
    wait('"Saved"')
    command(30, "a")
    click("Rewrite...")
    enter()
    click("Replace")
    command(31, "s")
    wait('"UTC\\+01:00"')
    shot("4-saved")
    print("Replace, undo and save kept the document one that Home reads")

    refused("fail", "The model could not answer: asked to fail")
    refused("cut", "The model stopped before the text was whole.")
    refused("binary", "The model did not answer with text.")
    refused("empty", "The model gave no text.")
    refused("huge", "The new text would exceed 4096 bytes.")
    home.wait_console("model: the editor took no more")
    ask("hold")
    wait('"Writing[.]{3}"')
    click("Stop")
    home.wait_console("model: the editor dropped its answer")
    click("Cancel")
    print("Answers that failed left the text as it was, and Stop reached the model")

    # An answer that fails while the person is in the new text, which goes,
    # gives the keys back to the instruction.
    ask("late")
    click("offset_minutes")
    type_("7")
    wait('"[a-z_]*7[a-z_]*"')
    assert '"Stop"' in garden("tree"), "the answer failed before the person typed"
    wait('"The model could not answer: asked to fail late"')
    type_("r")
    wait('"later"')
    click("Cancel")
    wait('"Rewrite[.]{3}"')

    # In the file they keep the keys.
    ask("late")
    wait('"Stop"')
    click("offset_minutes = 60", first=True)
    type_("7")
    wait('"[a-z_]*7[a-z_]* = 60"')
    assert '"Stop"' in garden("tree"), "the answer failed before the person typed"
    wait('"The model could not answer: asked to fail late"')
    type_("8")
    wait('"[a-z_]*78[a-z_]* = 60"')
    command(44, "z")
    command(44, "z")
    wait('"Saved"')
    click("Cancel")
    wait('"offset_minutes = 60"')

    # The new text can be emptied and written again.
    ask("shorter")
    wait('"Replace"')
    click("offset_minutes = 60", first=False)
    command(30, "a")
    shown = garden("tree").count('"offset_minutes = 60"')
    garden("input", "key 14 down", "key 14 up")
    for _ in range(100):
        if garden("tree").count('"offset_minutes = 60"') < shown:
            break
        settings.time.sleep(.1)
    else:
        raise AssertionError("the new text was not emptied")
    type_("offset_minutes = 45")
    wait('"offset_minutes = 45"')
    click("Discard")
    wait('"Rewrite[.]{3}"')

    # A code fence around the whole answer is not part of the text.
    ask("fenced")
    wait('"Replace"')
    wait('"offset_minutes = 90"')
    assert "```" not in garden("tree")
    click("Discard")
    wait('"Rewrite[.]{3}"')

    # What the person wrote meanwhile stays.
    ask("shorter")
    wait('"Replace"')
    click("offset_minutes = 60", first=True)
    type_("0")
    click("Replace")
    wait('"The selected text has changed since."')
    shot("5-changed")
    click("Discard")
    wait('"Unsaved changes"')
    garden("halt")


def closed_midway():
    boot()
    write_to_home("tell me and leave")
    open_clock()
    click("Edit as Text")
    wait('"offset_minutes = 60"')
    ask("shorter")
    wait('"1 answer ahead"')
    caption_menu(garden)
    click("Close Window")
    home.wait_console("model: it left the queue")
    for _ in range(100):
        if WHOLE in garden("thread", "read", "3"):
            break
        settings.time.sleep(.1)
    else:
        raise AssertionError("the thread's answer is not whole")
    print("Closing the editor in the queue left the thread's answer whole")


def run(out, tree):
    def shot(label):
        garden("shot", "-f", out / (label + ".png"))

    garden("boot", "offscreen=1", "network=0", "service=0", "gateway=0", "source=1",
           "_build/apps/gateway.g.bin", "_build/apps/source.bin")
    # Home compiles the editor from this tree, which needs none of the tests.
    shutil.copytree(home.ROOT / "src", tree, ignore=shutil.ignore_patterns("c", ".base", "tests"))
    garden("src", "import", tree)
    garden("halt")
    beside_a_thread(shot)
    closed_midway()
    assert ": fault:" not in home.CONSOLE.read_text(errors="replace")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, help="keep screenshots here")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=home.BUILD) as tmp, tempfile.TemporaryDirectory() as profile:
        out = (args.out or Path(tmp)).resolve()
        out.mkdir(parents=True, exist_ok=True)
        os.environ["GARDEN_PROFILE"] = profile
        disk = Path(profile) / "disk.img"
        with disk.open("xb") as f:
            f.truncate(1 << 30)
        link = home.BUILD / (home.NAME + ".store.img")
        link.symlink_to(disk)
        try:
            run(out, Path(tmp) / "src")
        except Exception:
            print(home.CONSOLE.read_text(errors="replace")[-3000:])
            raise
        finally:
            subprocess.run([home.BUILD / "garden", "halt", "-n", home.NAME], cwd=home.ROOT,
                           stdout=subprocess.DEVNULL, timeout=30)
            link.unlink(missing_ok=True)
