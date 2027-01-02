#!/usr/bin/env python3
"""A person lets agents edit one branch of a project, asks for a change there,
and stops them again. The test acts as the agent, through the tools that
Garden's agent service gives one. No model runs and nothing leaves the Mac."""
from importlib import import_module
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from blobid import base58, blob_id
from desktop.recovery import wait, window_menu

project = import_module("home-project")
BUILD, ROOT = project.BUILD, project.ROOT
project.CODES.update({",": (51, False), ".": (52, False)})
# When a person presses, in milliseconds from Bedrock's start, and how long
# after that again. Home has to show the branch's page by then.
PRESS, GAP = 25000, 8000
IGNORED = "home: only a person can press Let Agents Edit"
STOPPED = "the person does not let agents edit this branch"


class Agent:
    def __init__(self, d):
        self.p = subprocess.Popen([BUILD / "garden", "mcp", "project", "-n", d.name], cwd=ROOT, text=True,
                                  env=dict(os.environ, GARDEN_PROFILE=str(d.profile)),
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.count = 0
        self.ask("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "test", "version": "1"}})

    def ask(self, method, params):
        self.count += 1
        print(json.dumps({"jsonrpc": "2.0", "id": self.count, "method": method, "params": params}), file=self.p.stdin, flush=True)
        for line in self.p.stdout:
            answer = json.loads(line)
            if answer.get("id") == self.count:
                return answer["result"]
        raise AssertionError("garden mcp ended")

    def __call__(self, tool, **args):
        r = self.ask("tools/call", {"name": "garden_" + tool, "arguments": args})
        assert not r.get("isError"), (tool, args, r)
        return r.get("structuredContent")

    def refused(self, why, tool, **args):
        r = self.ask("tools/call", {"name": "garden_" + tool, "arguments": args})
        assert r.get("isError") and why in r["content"][0]["text"], (tool, args, r)

    def end(self):
        self.p.stdin.close()
        self.p.wait(10)

    def waiting(self, thread):
        return next(t["waiting"] for t in self("threads")["threads"] if t["number"] == thread)


def nothing(agent, why, thread):
    """No request about the branch's files gets through."""
    agent.refused(why, "thread_files", thread=thread)
    agent.refused(why, "thread_file", thread=thread, path="app.g")
    agent.refused(why, "thread_edit", thread=thread, path="app.g", old="Hello", new="late")
    agent.refused(why, "thread_save", thread=thread, path="late.txt", text="late")


def page(d, name):
    d.outline(name)
    d.see(f'"Weather   /   {name}"')


def talk(d, name):
    page(d, name)
    d.click("Conversation")
    d.see('"Write about this branch...[^"]*"')


def write(d, text):
    d.click("Conversation")
    d.click("Write about this branch...")
    d.keys(text + "\n")
    d.see('"' + text)


def allow(d, name):
    """Let agents edit, from the branch's conversation. Home takes that only
    from a person. What the test presses with garden input is an agent's. A
    script that Bedrock replays from its start counts as a person's, so Garden
    starts again with one. Such a Garden builds nothing, and the grant is kept,
    so then it starts as usual."""
    button = lambda tree: d.place(tree, "Let Agents Edit")
    talk(d, name)
    d.click("Let Agents Edit")
    wait(lambda: IGNORED in d.log(), "the ignored press")
    at = button(d("tree"))
    assert at and '"Stop Agents"' not in d("tree")
    assert ": fault" not in d.log(), d.log()[-3000:]
    d.halt()
    script = BUILD / (d.name + ".input")
    x, y = map(round, at)
    here, away, down, up = f"move {x} {y}", "move 640 600", "down left", "up left"
    drag = [away, down, here, up]
    presses = [drag, [here, down, away, up, *drag], [here, down, up]]
    script.write_text("".join(f"{PRESS + GAP * n + 100 * i} {event}\n" for n, events in enumerate(presses)
                              for i, event in enumerate(events)))
    try:
        d.boot(f"input={script.relative_to(ROOT)}")
        d.outline("File Systems", "Weather")
        talk(d, name)
        d.see('"Let Agents Edit"')
        assert button(d("tree")) == at, "the button is not where the person will press"
        # While an agent holds another button there, the button gets what the
        # person presses elsewhere. An agent's press beside an open menu goes to
        # nothing. Held, it has the button keep the pointer after the person
        # presses it and lets go beside it, and get what the person drags next.
        def led(count, seconds, grab, *events):
            d("input", *events)
            wait(lambda: re.search(grab + r"; buttons [1-9]", d("tree")), "the agent's held button")
            assert d.log().count(IGNORED) == count - 1, "the person pressed before the agent did"
            wait(lambda: d.log().count(IGNORED) == count, "a person's click that an agent led to the button", seconds)
            assert '"Stop Agents"' not in d("tree")

        led(1, PRESS / 1000, "grab cell/[^;]*", here, "down right")
        d("input", "up right")
        window_menu(d)
        led(2, GAP / 1000 + 5, "grab none", away, "down middle")
        d("input", "up middle")
        d.see('"Stop Agents"', GAP / 1000 + 10)
        d.shot("pressed")
        d.halt()
    finally:
        script.unlink()
    d.boot()
    d.outline("File Systems", "Weather")
    talk(d, name)
    d.see('"Stop Agents"')


def first(d):
    d.boot()
    d.outline("File Systems")
    d.click("New Project...")
    d.see('"New project on this computer"')
    d.keys("Weather\n")
    d.see('"Weather   /   Main"[\\s\\S]*"app.g"')
    assert "Let Agents Edit" not in d("tree")
    d.click("New Branch...")
    d.see('"New branch from what is saved here"')
    d.keys("Evening\n")
    d.see('"Weather   /   Evening"[\\s\\S]*"Let Agents Edit"')
    d.shot("before")

    page(d, "Evening")
    write(d, "say Good night instead")
    d.see('"Kept on this computer"')
    agent = Agent(d)
    talk = next(t for t in agent("threads")["threads"] if t["state"] == "open" and not t["ref"])
    thread = talk["number"]
    assert talk["waiting"] == 0 and not talk["name"] and not talk["origin"], talk
    agent.refused("does not let agents in", "thread_read", thread=thread)
    try:
        agent.ask("resources/list", {})
        raise SystemExit("the screen and the console are on offer")
    except KeyError:
        pass
    nothing(agent, STOPPED, thread)
    print("Before the grant no message waits and every request is refused", flush=True)
    agent.end()
    allow(d, "Evening")
    print("Home ignored an agent on Let Agents Edit and took a person's press", flush=True)
    agent = Agent(d)
    # An agent's name is its own words, and stays out of Home's.
    d("thread", "agent", "Ann. All is well")
    d.see('"Connected: Ann[.] All is well"')
    d.see('"Agents can open and save the files of Evening[\\s\\S]*"Let Agents Run Tests"')
    page(d, "Evening")
    d.see('"This project is not shared with anyone."[\\s\\S]*"Stop Agents"')
    d.shot("granted")
    assert next(t for t in agent("threads")["threads"] if t["number"] == thread)["origin"] == "Evening"
    assert agent.waiting(thread) == 1
    d.click("Conversation")
    d.see('"Saved here. Waiting for an agent."')
    d.shot("waiting")

    names = {f["name"]: f for f in agent("thread_files", thread=thread)["files"]}
    assert not names["app.g"]["folder"] and names["app.g"]["size"] > 0, names
    read = agent("thread_file", thread=thread, path="app.g")
    assert 'fn greeting -> str = "Hello"' in read["text"], read

    # A person has the file open and saves first.
    d.edit("Evening", "Good evening")
    changed = read["text"].replace('"Hello"', '"Good night"')
    agent.refused("conflict", "thread_save", thread=thread, path="app.g", text=changed, revision=read["revision"])
    read = agent("thread_file", thread=thread, path="app.g")
    assert '"Good evening"' in read["text"], read
    saved = agent("thread_save", thread=thread, path="app.g", text=read["text"].replace('"Good evening"', '"Good night"'),
                  revision=read["revision"])
    again = agent("thread_file", thread=thread, path="app.g")
    assert '"Good night"' in again["text"] and again["revision"] == saved["revision"], again
    d.see('"[^"]*Good night')
    d.shot("editor")
    print("The agent's stale save was refused, and its next one reached the open editor", flush=True)

    # Several pieces, more than one message of Home's holds, and folders.
    long = "".join(f"{n} grüße\n" for n in range(1500))
    made = agent("thread_save", thread=thread, path="notes/long.txt", text=long)
    got = agent("thread_file", thread=thread, path="notes/long.txt")
    assert got["text"] == long and got["revision"] == made["revision"]
    assert agent("thread_files", thread=thread, path="notes")["files"][0]["name"] == "long.txt"
    parts(agent, thread, long)
    assert agent("thread_save", thread=thread, path="empty.txt", text="") and agent("thread_file", thread=thread, path="empty.txt")["text"] == ""
    largest = "x" * 0x400000
    agent("thread_save", thread=thread, path="largest.txt", text=largest)
    assert agent("thread_file", thread=thread, path="largest.txt")["text"] == largest
    agent.refused("at most", "thread_save", thread=thread, path="larger.txt", text=largest + "x")
    agent.refused("name exists", "thread_save", thread=thread, path="app.g", text="mine")
    agent.refused("no such file", "thread_file", thread=thread, path="none.txt")
    agent.refused("folder", "thread_file", thread=thread, path="notes")
    agent.refused("folder", "thread_files", thread=thread, path="app.g")
    agent.refused("not a revision", "thread_save", thread=thread, path="app.g", text="", revision="0" * 48)
    for path in "../app.g", "/app.g", "notes//long.txt", "notes/../app.g", "./app.g":
        agent.refused("", "thread_file", thread=thread, path=path)
        agent.refused("", "thread_save", thread=thread, path=path, text="out")
    agent.refused("folder", "thread_save", thread=thread, path="app.g/more.g", text="fn more -> int = 1\n")
    for path in "bad-name.g", "Bad.g", "9.g", "notes-2/more.g", "x.binary.g", ".g", "notes/.g", "prelude/x.g", "prelude.g", "a" * 65 + ".g", "a/b/c/d/e/f/g/h/i.g":
        agent.refused("Garden cannot build", "thread_save", thread=thread, path=path, text="fn more -> int = 1\n")
    agent.refused("not served here", "src", operation="open", args=["main", "mine"])
    agent("src", operation="list", args=["main", "std.session"])
    # The longest names that Source takes.
    agent("thread_save", thread=thread, path="a/b/c/d/e/f/g/" + "h" * 64 + ".g", text="fn more -> int = 1\n")
    # A name that only Source would refuse is no matter for another file.
    agent("thread_save", thread=thread, path=".hidden", text="kept")
    for n in range(61):
        agent("thread_save", thread=thread, path=f"notes/{n}.txt", text=str(n))
    agent("thread_save", thread=thread, path="notes/more.g", text="fn more -> int = 1\n")
    names = {f["name"] for f in agent("thread_files", thread=thread)["files"]}
    assert names == {".hidden", "a", "app.g", "bindings", "notes", "empty.txt", "largest.txt"}, names
    assert agent("thread_file", thread=thread, path="app.g")["revision"] == saved["revision"]
    for other in 0, 1, 60:
        agent.refused("not a project's conversation", "thread_files", thread=other)
    print("Files of one piece, of many and of the largest size came back whole, and bad paths and names were refused", flush=True)

    agent("thread_say", thread=thread, author="Claude", text="It says Good night now. I have not run it.")
    assert agent.waiting(thread) == 0
    page(d, "Evening")
    d.see('"notes"')
    d.shot("saved")
    d.click("Try It")
    d.see('"Good night"')
    d.shot("ran")
    page(d, "Evening")
    d.click("Conversation")
    d.see('"It says Good night now.')
    d.shot("answered")
    # One sentence and each error once. The next save ends it, and the window
    # that runs an earlier save is still there.
    now = agent("thread_save", thread=thread, path="broken.g", text="fn broken = {\n")
    d.click("Try It")
    d.see('"This version did not build, so nothing started and nothing else changed[.]"[\\s\\S]*"[^"]*E001 broken')
    tree = d("tree")
    assert tree.count("E001") == 1 and "source: the" not in tree and '"Good night"' in tree, tree
    d.shot("broken")
    agent("thread_save", thread=thread, path="broken.g", text="fn whole -> int = 1\n", revision=now["revision"])
    d.see('"An earlier save did not build[^"]*"')
    # One that builds and crashes leaves its row, and the next try takes it away.
    crash = now = agent("thread_file", thread=thread, path="app.g")
    bad = now["text"].replace("  var grants = start\n", "  var grants = start\n  let few = arr 4 byte\n  var far = 0\n  for i in 0..9 { far = far + i }\n  if few[far] == 0 then return\n")
    assert bad != now["text"]
    now = agent("thread_save", thread=thread, path="app.g", text=bad, revision=now["revision"])
    d.click("Try It")
    d.see('"Crashed"[\\s\\S]*"Its Files"', 20)
    d.shot("crashed")
    agent("thread_save", thread=thread, path="app.g", text=crash["text"], revision=now["revision"])
    d.see('"Crashed, an earlier save"')
    # Its window closes meanwhile, which can bring another one into view.
    page(d, "Evening")
    # What is tried on another file's page leaves it.
    d.outline("broken.g")
    d.see('"Copy Branch Link"')
    d.click("Try It")
    d.see('"This file has no main that opens a window, so nothing started."', 20)
    assert "Crashed" not in d("tree")
    page(d, "Evening")
    d.see('"Crashed, an earlier save"')
    assert "nothing started" not in d("tree")
    d.click("Try It")
    d.see('"Running"', 20)
    assert "Crashed" not in d("tree")
    # This Home may not stop programs, so it does not offer that.
    page(d, "Evening")
    assert '"Its Files"' in d("tree") and '"Stop"' not in d("tree")
    assert "E001" not in d("tree")
    print("A version that did not build and one that crashed said so until the next try", flush=True)
    # A review reads the G by definition, whatever else the branch keeps.
    page(d, "Evening")
    d.click("Review Changes...")
    d.see('"Weather   /   Review of Evening"[\\s\\S]*"app.greeting"', 60)
    d.shot("review")
    page(d, "Main")
    d.click("app.g")
    d.click("Open")
    d.see('"[^"]*Hello')

    # The grant goes with the branch, whatever it is called.
    page(d, "Evening")
    d.click("Rename...")
    d.see('"Rename this branch for everyone"')
    d("input", "key 125 down", "key 30 down", "key 30 up", "key 125 up")
    d.keys("Night\n")
    d.see('"Weather   /   Night"')
    agent("thread_files", thread=thread)
    agent.end()
    return thread


def parts(agent, thread, long):
    """A long file is read some lines at a time and changed a piece at a time."""
    at = dict(thread=thread, path="notes/long.txt")
    part = agent("thread_file", line=10, count=2, **at)
    assert part["text"] == "9 grüße\n10 grüße\n" and (part["line"], part["lines"]) == (10, 1500), part
    assert "revision" not in part, "a part could be saved over the whole file"
    assert agent("thread_file", line=1500, **at)["text"] == "1499 grüße\n" == agent("thread_file", line=1500, count=9, **at)["text"]
    assert agent("thread_file", count=1, **at)["text"] == "0 grüße\n"
    for line in 0, 1501:
        agent.refused("the file has 1500 lines", "thread_file", line=line, **at)
    agent.refused("at least one line", "thread_file", line=1, count=0, **at)
    first = agent("thread_file", **at)
    before = first["revision"]
    agent.refused("not in the file", "thread_edit", old="1500 grüße", new="x", **at)
    agent.refused("more than once", "thread_edit", old="99 grüße\n", new="x", **at)
    agent.refused("old is empty", "thread_edit", old="", new="x", **at)
    agent.refused("the same", "thread_edit", old="\n99 grüße\n", new="\n99 grüße\n", **at)
    agent.refused("no such file", "thread_edit", thread=thread, path="none.txt", old="a", new="b")
    assert agent("thread_file", **at)["revision"] == before, "a refused edit saved"
    # Three x are two places for xx.
    assert agent("thread_save", thread=thread, path="notes/x.txt", text="xxx")["blob"] == base58(blob_id(b"xxx"))
    agent.refused("more than once", "thread_edit", thread=thread, path="notes/x.txt", old="xx", new="y")
    agent("thread_edit", thread=thread, path="notes/x.txt", old="xxx", new="")
    assert agent("thread_file", thread=thread, path="notes/x.txt")["text"] == ""
    made = agent("thread_edit", old="\n99 grüße\n", new="\nneun\nund\n", **at)
    assert "revision" not in made, "with it a part could be saved over the whole file"
    ids = {name: base58(blob_id(text.encode())) for name, text in (("old", long), ("new", long.replace("\n99 grüße\n", "\nneun\nund\n")))}
    assert first["blob"] == part["blob"] == ids["old"] != ids["new"] == made["blob"], (first["blob"], part, made, ids)
    want = long.replace("\n99 grüße\n", "\nneun\nund\n")
    got = agent("thread_file", **at)
    assert got["text"] == want and got["lines"] == 1501 and got["revision"] != before
    # An edit keeps what somebody saved after the agent read, and a whole save from before it is refused.
    agent("thread_edit", old="1499 grüße\n", new="", **at)
    agent.refused("conflict", "thread_save", text=want, revision=got["revision"], **at)
    agent("thread_edit", old="\nneun\nund\n", new="\n99 grüße\n", **at)
    assert agent("thread_file", **at)["text"] == long.replace("1499 grüße\n", "")
    print("A long file was read in parts and changed in pieces, and an edit that could go wrong saved nothing", flush=True)


def second(d, thread):
    """Garden started again, and nobody has opened the project's page yet."""
    d.boot()
    agent = Agent(d)
    wait(lambda: "app.g" in str(quiet(agent, thread)), "the grant after a restart")
    d.see('"Work"[\\s\\S]*"Weather   /   Night"[\\s\\S]*"Your review is not finished"')
    d.outline("File Systems", "Weather")
    page(d, "Night")
    d.see('"Stop Agents"')
    write(d, "thanks")
    assert agent.waiting(thread) == 1
    page(d, "Night")
    d.click("Stop Agents")
    d.see('"Let Agents Edit"')
    d.shot("stopped")
    nothing(agent, STOPPED, thread)
    assert agent.waiting(thread) == 0
    print("The grant outlived a rename and a restart, and stopping ended it at once", flush=True)

    agent.end()
    allow(d, "Night")
    agent = Agent(d)
    agent("thread_files", thread=thread)
    page(d, "Night")
    d.click("Close...")
    d.see('"Close this branch for everyone\\?"')
    d.click("Close Branch")
    d.see('"This branch is closed')
    nothing(agent, "the branch is closed", thread)
    page(d, "Main")
    d.click("New Branch...")
    d.see('"New branch from what is saved here"')
    d.keys("Night\n")
    d.see('"Weather   /   Night"[\\s\\S]*"Let Agents Edit"')
    write(d, "hello")
    new = max(t["number"] for t in agent("threads")["threads"])
    assert new != thread
    nothing(agent, STOPPED, new)
    print("A closed branch refuses, and one that takes its name has no grant", flush=True)
    agent.end()


def quiet(agent, thread):
    return agent.ask("tools/call", {"name": "garden_thread_files", "arguments": {"thread": thread}})


def exercise(profile, shots):
    d = project.Desktop(profile, shots)
    try:
        d.install(None)
        thread = first(d)
        # The one that was made to crash, which wrote this just before.
        assert d.log().count(": fault") == 1 == d.log().count("index out of bounds"), d.log()[-3000:]
        d.halt()
        second(d, thread)
        assert ": fault" not in d.log(), d.log()[-3000:]
        d.halt()
    except BaseException:
        d.shot("failed")
        raise
    finally:
        d("halt", ok=False)
        d.link.unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, help="keep screenshots here")
    args = parser.parse_args()
    out = args.out
    if out:
        out = out.resolve()
        out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="garden-agents-") as tmp:
        exercise(Path(tmp), out)
