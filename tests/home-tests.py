#!/usr/bin/env python3
"""A person lets agents test one branch of a project. The test acts as the
agent, through the tools that Garden's agent service gives one, and presses as
the person where only a person may. No model runs and nothing leaves the Mac.
Garden is installed and the grants given once. The parts then run side by side,
each on its own copy of that disk."""
from importlib import import_module
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import threading
import time

from desktop.recovery import wait

agents = import_module("home-agents")
Agent, project = agents.Agent, agents.project
BUILD, ROOT = agents.BUILD, agents.ROOT
# When the person presses, in milliseconds from Bedrock's start. Home has to
# show the branch's page by then.
PRESS = 40000
DENIED = "does not let agents run tests on this branch"
EDIT, TEST = "Let Agents Edit", "Let Agents Run Tests"

GREETING = '''-- run: hello, first
fn main = {
  let word = std.greeting.hello ()
  print word ", first\\n"
}
'''
LIBRARY = 'fn hello -> str = "hello"\n'
WRONG = '''-- run: hello
fn main = { print "goodbye\\n" }
'''
QUIET = 'fn main = { print "done\\n" }\n'
SLOW = '''-- run: old
fn main = {
  select { until (monotime () + 10sec) => { } }
  print "old\\n"
}
'''
ENDLESS = '''fn main = {
  print "started\\n"
  loop { select { until (monotime () + 1sec) => { } } }
}
'''
FAULT = '''fn main = {
  let a = arr 4 int
  var i = 3
  i = i + a[0] + 1
  print a[i] "\\n"
}
'''
WORDY = '''fn main = { for i in 0..100 { print "line " i "\\n" } }
'''
# Half as long again as the text of a result, and all of it is compared but
# what Bedrock says.
LONG = "-- run: bedrock: cell <n>: stopped\n" + "".join(f"-- run: line {i}{'.' * 150}\n" for i in range(20)) + '''fn main = {
  for i in 0..20 {
    print "line " i "%s\\n"
  }
}
''' % ("." * 150)


# More unresolved names than a result has room for.
MANY = "fn main = {\n" + "".join(f"  missing{i} ()\n" for i in range(150)) + "}\n"


# More files than a result has room to name, and what `lang fmt` makes of each.
CROWD = [f"tests/crowd/written_without_the_formatter_{i}.g" for i in range(20)]
# A long file with the same odd lines in several places.
ROWS = "".join(f"-- Row {i} of a table that nobody reads, with a comment long enough to keep.\nfn row{i} a int -> int = {{\n{'' if i % 7 else chr(10)}  let b = a + 1\n  b * 2\n}}\n\n" for i in range(40)) + QUIET
# As many odd lines as good ones, which would take more edits than it is worth.
DENSE = "fn main = {\n" + "".join(f'  print "{i}\\n"{" " * (i % 2)}\n' for i in range(40)) + "}\n"
NOWHERE = "fn main = {\n" + "".join(f"  use std.nowhere{i}\n" for i in range(150)) + "}\n"
UNKNOWN = 'fn hello -> str = missing\n'
ODD, STANDARD = 'fn main = {   print "odd\\n" }\n\n', 'fn main = { print "odd\\n" }\n'


def person(d, name, label, then=lambda: None):
    """Press label on a branch's page as a person. Home takes what comes with
    garden input for an agent's, and a script that Bedrock replays from its
    start for a person's. A Garden with such a script builds nothing, and Home
    keeps the grant, so Garden starts as usual again afterwards."""
    page(d, name)
    d.click(label)
    wait(lambda: f"home: only a person can press {label}" in d.log(), "the ignored press")
    x, y = map(round, d.place(d("tree"), label))
    d.halt()
    script = BUILD / (d.name + ".input")
    script.write_text("".join(f"{PRESS + 100 * i} {e}\n" for i, e in enumerate([f"move {x} {y}", "down left", "up left"])))
    try:
        d.boot(f"input={script.relative_to(ROOT)}")
        d.outline("File Systems", "Weather")
        page(d, name)
        d.see(f'"{label}"')
        assert tuple(map(round, d.place(d("tree"), label))) == (x, y), "the button is not where the person will press"
        wait(lambda: f'"{label}"' not in d("tree"), "the person's press", PRESS / 1000 + 20)
        then()
        d.halt()
    finally:
        script.unlink()
    d.boot()
    d.outline("File Systems", "Weather")
    page(d, name)


def page(d, name):
    """A branch's page, of the last one with that name. A closed one stays."""
    d.outline("Main")
    d.see('"Weather   /   Main"')
    d.click(name)
    d.see(f'"Weather   /   {name}"')


def branch(d, name):
    d.outline("Main")
    d.see('"Weather   /   Main"')
    d.click("New Branch...")
    d.see('"New branch from what is saved here"')
    d.keys(name + "\n")
    d.see(f'"Weather   /   {name}"[\\s\\S]*"{EDIT}"')


def talk(d, name):
    page(d, name)
    agents.write(d, "test it")
    agent = Agent(d)
    thread = max(t["number"] for t in agent("threads")["threads"])
    agent.end()
    return thread


def save(agent, thread, path, text):
    old = agent.ask("tools/call", {"name": "garden_thread_file", "arguments": {"thread": thread, "path": path}})
    more = {} if old.get("isError") else {"revision": old["structuredContent"]["revision"]}
    agent("thread_save", thread=thread, path=path, text=text, **more)


def test(agent, thread, program, revision=None):
    return agent("thread_test", thread=thread, program=program,
                 revision=revision or agent("thread_tests", thread=thread)["revision"])


def copied(agent, thread, out, folder=""):
    """The branch's files on the Mac."""
    for f in agent("thread_files", thread=thread, path=folder)["files"]:
        path = f"{folder}/{f['name']}".lstrip("/")
        if f["folder"]:
            copied(agent, thread, out, path)
        else:
            (out / path).parent.mkdir(parents=True, exist_ok=True)
            (out / path).write_text(agent("thread_file", thread=thread, path=path)["text"])


def formatted(root, path):
    """What `lang fmt` writes for one of the files."""
    return subprocess.check_output([BUILD / "lang", "fmt", root, root / path], text=True)


def standard(agent, thread, path, want):
    """Put a file in the standard layout with the agent's tools alone."""
    said = agent("thread_layout", thread=thread, path=path, revision=agent("thread_tests", thread=thread)["revision"])
    assert not ("edits" in said and "text" in said), said
    last = None
    for e in said.get("edits", []):
        last = agent("thread_edit", thread=thread, path=path, **e)
    if "text" in said:
        last = agent("thread_save", thread=thread, path=path, text=said["text"], revision=said["revision"])
    got = agent("thread_file", thread=thread, path=path)
    assert got["text"] == want and got["blob"] == said["blob"], (got, said)
    assert last is None or last["blob"] == said["blob"], (last, said)
    return said


def files(agent, thread):
    for path, text in (("tests/quiet.g", QUIET), ("tests/slow.g", SLOW), ("tests/endless.g", ENDLESS)):
        save(agent, thread, path, text)


def nothing(agent, why, thread, revision="1" * 31 + "2"):
    agent.refused(why, "thread_tests", thread=thread)
    agent.refused(why, "thread_test", thread=thread, program="tests.greeting.main", revision=revision)
    agent.refused(why, "thread_test_stop", thread=thread, run=1)
    agent.refused(why, "thread_layout", thread=thread, path="app.g", revision=revision)
    agent.refused(why, "thread_review", thread=thread, revision=revision, message="please")


def background(d, call):
    """Run call with an agent of its own, as a second conversation would."""
    out = {}

    def work():
        agent = Agent(d)
        try:
            out["result"] = call(agent)
        except BaseException as e:
            out["error"] = e
        agent.end()

    t = threading.Thread(target=work)
    t.start()

    def end():
        t.join(150)
        assert not t.is_alive() and "error" not in out, out
        return out["result"]
    return end


def state(agent, thread, number):
    return next(r for r in agent("thread_tests", thread=thread)["runs"] if r["run"] == number)


def running(agent, thread):
    def one():
        return next((r for r in agent("thread_tests", thread=thread)["runs"] if r["state"] == "running"), None)
    return wait(one, "the running test", 60)["run"]


def grant(d):
    """Editing alone runs nothing. Then the person lets agents test."""
    d.boot()
    d.outline("File Systems")
    d.click("New Project...")
    d.see('"New project on this computer"')
    d.keys("Weather\n")
    d.see('"Weather   /   Main"[\\s\\S]*"app.g"')
    branch(d, "Evening")
    thread = talk(d, "Evening")
    page(d, "Evening")
    assert TEST not in d("tree")
    agent = Agent(d)
    nothing(agent, "does not let agents edit this branch", thread)
    agent.end()
    person(d, "Evening", EDIT)
    agent = Agent(d)
    agent("thread_files", thread=thread)
    nothing(agent, DENIED, thread)
    d.see(f'"{TEST}"')
    d.shot("edit-only")
    print("Before the second grant every request to test is refused, also with editing allowed", flush=True)
    agent.end()
    person(d, "Evening", TEST)
    d.see('"Agents can test this branch. 20 runs are left[^"]*"[\\s\\S]*"Stop Tests"')
    d.shot("granted")
    return thread


def results(d, agent, thread):
    """Each way a run can end, with the branch's files as they are."""
    for path, text in (("std/greeting.g", LIBRARY), ("tests/greeting.g", GREETING), ("tests/wrong.g", WRONG), ("tests/quiet.g", QUIET),
                       ("tests/slow.g", SLOW), ("tests/endless.g", ENDLESS), ("tests/faulty.g", FAULT), ("tests/wordy.g", WORDY), ("tests/long.g", LONG), ("tests/many.g", MANY), ("tests/longer.g", LONG.replace("-- run: line 0.", "-- run: line 1."))):
        save(agent, thread, path, text)
    at = agent("thread_tests", thread=thread)
    assert at["runs_left"] == 20 and not at["runs"] and at["revision"], at
    good = test(agent, thread, "tests.greeting.main", at["revision"])
    assert good["passed"] and good["checked"] and good["code"] == 0 and good["text"] == "hello, first\n", good
    assert good["revision"] == at["revision"] and good["input"] and good["base"], good
    assert "unformatted" not in good, good
    bad = test(agent, thread, "tests.wrong.main")
    assert bad["state"] == "exited" and bad["code"] == 0 and not bad["passed"] and bad["text"] == "goodbye\n", bad
    plain = test(agent, thread, "tests.quiet.main")
    assert plain["passed"] and not plain["checked"], plain
    fault = test(agent, thread, "tests.faulty.main")
    assert fault["state"] != "refused" and not fault["passed"] and fault["text"], fault
    cut = test(agent, thread, "tests.wordy.main")
    assert cut["cut"] and not cut["passed"] and not cut["checked"] and "line 99" in cut["text"], cut
    # The reason is in the data too, which is all that some agents see.
    assert "not a pass, what it printed could not be checked" in cut["verdict"] and "passed" in good["verdict"], (cut, good)
    long = test(agent, thread, "tests.long.main")
    assert long["passed"] and long["checked"] and long["cut"] and long["text"].startswith("line ") and long["text"].endswith("line 19" + "." * 150 + "\n"), long
    longer = test(agent, thread, "tests.longer.main")
    assert longer["code"] == 0 and longer["checked"] and longer["cut"] and not longer["passed"], longer
    many = test(agent, thread, "tests.many.main")
    assert many["state"] == "rejected" and many["cut"] and "missing0" in many["text"], many
    none = test(agent, thread, "tests.nothing.main")
    assert none["state"] == "rejected" and "tests.nothing.main" in none["text"], none
    window = test(agent, thread, "app.main")
    assert not window["passed"] and window["state"] in ("refused", "faulted", "exited"), window
    agent.refused("not at that revision", "thread_test", thread=thread, program="tests.quiet.main", revision=good["base"])
    for name in "tests", "tests..main", ".main", "tests/quiet.main", "tests.quiet.main\n":
        agent.refused("not a program's full name", "thread_test", thread=thread, program=name, revision=at["revision"])
    left = agent("thread_tests", thread=thread)
    assert left["runs_left"] == 10 and len(left["runs"]) == 10, left
    save(agent, thread, "std/greeting.g", 'fn hello -> str = missing\n')
    broken = test(agent, thread, "tests.greeting.main")
    assert broken["state"] == "rejected" and "missing" in broken["text"], broken
    page(d, "Evening")
    d.click("tests.greeting.main", first=True)
    d.see('"Did not build, this version"[\\s\\S]*missing')
    d.shot("diagnostics")
    print("A pass, wrong output, a crash, too much output and errors in the source are each told apart", flush=True)
    layout(d, agent, thread, long)
    for left in range(4, -1, -1):
        last = test(agent, thread, "tests.quiet.main")
        assert agent("thread_tests", thread=thread)["runs_left"] == left
    agent.refused("no runs are left", "thread_test", thread=thread, program="tests.quiet.main", revision=last["revision"])
    d.click("Allow 20 More")
    wait(lambda: "home: only a person can press Allow 20 More" in d.log(), "the ignored press")
    assert agent("thread_tests", thread=thread)["runs_left"] == 0
    d.see('"[^"]*No runs are left[^"]*"[\\s\\S]*"Stop Tests"[\\s\\S]*"Show All Tests"')
    d.shot("spent")
    print("After 20 runs an agent gets no more, also not by pressing the button itself", flush=True)


def layout(d, agent, thread, long):
    """A result names the files that `lang fmt` would change, and is the same
    without them, also with the longest text, which long had before. A plain
    save of the standard form ends it. Four runs."""
    def run(program="tests.quiet.main"):
        r = test(agent, thread, program)
        return r, r.pop("unformatted", None)
    plain = {"passed": True, "checked": False, "state": "exited", "code": 0, "text": "done\n"}
    save(agent, thread, CROWD[0], ODD)
    one, named = run()
    assert named == {"count": 1, "paths": [CROWD[0]]} and plain.items() <= one.items(), (one, named)
    page(d, "Evening")
    d.click("tests.quiet.main", first=True)
    d.see('"1 G file is not in the standard layout[^"]*"[\\s\\S]*"' + re.escape(CROWD[0]) + '"')
    d.shot("unformatted")
    said = agent.ask("tools/call", {"name": "garden_thread_tests", "arguments": {"thread": thread}})["content"]
    assert any("standard layout" in c["text"] and CROWD[0] in c["text"] for c in said), said
    for path in CROWD[1:]:
        save(agent, thread, path, ODD)
    many, named = run("tests.long.main")
    paths = named["paths"]
    assert named["count"] == 20 and 1 < len(paths) < 20 and paths == sorted(CROWD)[:len(paths)], named
    assert all(many[key] == long[key] for key in (*plain, "cut")), many
    broken, named = run("tests.greeting.main")
    assert broken["state"] == "rejected" and "missing" in broken["text"], broken
    for path in CROWD:
        save(agent, thread, path, STANDARD)
    fixed, named = run()
    assert named is None and plain.items() <= fixed.items(), (fixed, named)
    print("Files in another layout were named and counted, changed no result, and were not named once saved in the standard one", flush=True)


def laid(d, agent, thread):
    """An agent asks for the standard layout and saves it itself. It is what
    `lang fmt` writes for the same files, and takes no run."""
    for path, text in (("tests/rows.g", ROWS), ("tests/odd.g", ODD), ("tests/dense.g", DENSE), ("tests/quiet.g", QUIET), ("std/greeting.g", UNKNOWN)):
        save(agent, thread, path, text)
    with tempfile.TemporaryDirectory(prefix="garden-laid-") as t:
        src = Path(t) / "src"
        shutil.copytree(ROOT / "src", src)
        copied(agent, thread, src)
        want = {path: formatted(src, path) for path in ("tests/rows.g", "tests/odd.g", "tests/dense.g", "std/greeting.g")}
    assert want["tests/odd.g"] == STANDARD and want["tests/rows.g"] != ROWS and want["std/greeting.g"] == UNKNOWN, want
    before = test(agent, thread, "tests.quiet.main")
    assert before["unformatted"]["paths"] == ["tests/dense.g", "tests/odd.g", "tests/rows.g"], before
    left = agent("thread_tests", thread=thread)
    asked = agent("thread_layout", thread=thread, path="tests/odd.g", revision=before["revision"])
    assert asked["text"] == STANDARD and agent("thread_tests", thread=thread) == left, asked
    for path in want:
        said = standard(agent, thread, path, want[path])
        # The name that greeting.g calls is nowhere. That is for a build to say.
        kind = {"tests/rows.g": "edits", "tests/odd.g": "text", "tests/dense.g": "text"}.get(path)
        assert kind in said if kind else set(said) == {"path", "blob"}, said
        assert set(standard(agent, thread, path, want[path])) == {"path", "blob"}
    agent.refused("not at that revision", "thread_layout", thread=thread, path="tests/odd.g", revision=before["revision"])
    save(agent, thread, "notes.txt", "fn   main = { }\n")
    at = agent("thread_tests", thread=thread)["revision"]
    for path in "notes.txt", "tests/none.g", "tests", "../app.g", "/app.g":
        agent.refused("no G file", "thread_layout", thread=thread, path=path, revision=at)
    agent.refused("not a path", "thread_layout", thread=thread, path="", revision=at)
    agent.refused("not a revision", "thread_layout", thread=thread, path="tests/odd.g", revision="0")
    for text, why in ("fn main = {\n", "tests.torn"), (QUIET.replace("{", "{ use std.nowhere\n "), "std.nowhere"), (NOWHERE, "There is more than is shown"):
        save(agent, thread, "tests/torn.g", text)
        at = agent("thread_tests", thread=thread)["revision"]
        for path in "tests/torn.g", "tests/odd.g":
            agent.refused(why, "thread_layout", thread=thread, path=path, revision=at)
    save(agent, thread, "tests/torn.g", QUIET)
    assert agent("thread_tests", thread=thread)["runs_left"] == left["runs_left"]
    after = test(agent, thread, "tests.quiet.main")
    assert after["passed"] and "unformatted" not in after, after
    print("An agent got the standard layout of a file, saved it with its own tools, and the bytes were those of lang fmt", flush=True)


def moves(d, agent, thread):
    """A save during a run changes neither the run nor its result."""
    files(agent, thread)
    at = agent("thread_tests", thread=thread)["revision"]
    end = background(d, lambda a: test(a, thread, "tests.slow.main", at))
    number = running(agent, thread)
    agent.refused("another test is running", "thread_test", thread=thread, program="tests.quiet.main", revision=at)
    agent.refused("another test is running", "thread_layout", thread=thread, path="tests/quiet.g", revision=at)
    save(agent, thread, "tests/slow.g", SLOW.replace("old", "new"))
    agent.refused("not at that revision", "thread_test", thread=thread, program="tests.quiet.main", revision=at)
    page(d, "Evening")
    d.see('"Running..., an earlier save"')
    d.shot("running")
    r = end()
    assert r["run"] == number and r["passed"] and r["text"] == "old\n" and r["revision"] == at, r
    now = agent("thread_tests", thread=thread)
    assert now["revision"] != at and state(agent, thread, number) == r, now
    ends = [background(d, lambda a: a.ask("tools/call", {"name": "garden_thread_test", "arguments": {
        "thread": thread, "program": "tests.slow.main", "revision": now["revision"]}})) for _ in range(2)]
    both = [end() for end in ends]
    assert sorted(bool(b.get("isError")) for b in both) == [False, True], both
    assert any("another test is running" in b["content"][0]["text"] for b in both), both
    assert agent("thread_tests", thread=thread)["runs_left"] == now["runs_left"] - 1
    print("Of two agents that start a test at once, one runs it and the other is told", flush=True)
    branch(d, "Morning")
    other = talk(d, "Morning")
    nothing(agent, "does not let agents edit this branch", other, at)
    assert agent("thread_tests", thread=thread)["revision"] == now["revision"]
    save(agent, thread, "tests/quiet.g", QUIET + "\n")
    now = agent("thread_tests", thread=thread)
    agent.refused("no test of that revision", "thread_review", thread=thread, revision=now["revision"], message="untested")
    agent.refused("more than 12 lines", "thread_review", thread=thread, revision=at, message="x\n" * 12)
    asked = agent("thread_review", thread=thread, revision=at, message="Say old.\nThe test passes.")
    assert asked == {"revision": at, "run": number}, asked
    held = agent("thread_tests", thread=thread)["review"]
    assert held == {"run": number, "revision": at, "base": r["base"], "message": "Say old.\nThe test passes."}, held
    page(d, "Evening")
    # An agent's words come after what stops agents.
    d.see('"Stop Tests"[\\s\\S]*"An agent asks you to review an earlier save[\\s\\S]*tests.slow.main at that version: Passed[\\s\\S]*Say old')
    d.shot("asked")
    print("A save during a run left the result with the revision that was run, and that one can be reviewed", flush=True)


def stops(d, agent, thread):
    """The agent, the owner and the clock."""
    files(agent, thread)
    at = agent("thread_tests", thread=thread)["revision"]
    end = background(d, lambda a: test(a, thread, "tests.endless.main", at))
    agent("thread_test_stop", thread=thread, run=running(agent, thread))
    r = end()
    assert r["state"] == "stopped" and r["text"] == "started\n" and not r["passed"], r
    agent.refused("no such run", "thread_test_stop", thread=thread, run=r["run"])
    end = background(d, lambda a: test(a, thread, "tests.endless.main", at))
    running(agent, thread)
    page(d, "Evening")
    d.click("Stop This Test")
    assert end()["state"] == "stopped"
    began = time.monotonic()
    late = test(agent, thread, "tests.endless.main", at)
    assert late["state"] == "stopped" and late["late"] and 55 < time.monotonic() - began < 90, late
    d.see('"Stopped after one minute, this version"')
    d.shot("late")
    cells = d("cells")
    assert "preview-" not in cells, cells
    print("The agent, the owner and one minute each stopped a program that does not end", flush=True)


def review(d, thread):
    """The next morning Home opens with the request, before the other branch."""
    d.halt()
    d.boot()
    d.see('"Work"[\\s\\S]*"Weather   /   Evening"[\\s\\S]*"Asks you to review its changes"[\\s\\S]*"Weather   /   Morning"')
    d.shot("work")
    d.click("Asks you to review its changes")
    # The newest run is of a later save than the one the request is for.
    d.see('"An agent asks[^"]*"[\\s\\S]*"Review These Changes..."[\\s\\S]*"tests.slow.main"[\\s\\S]*"Passed, an earlier save"')
    d.shot("conversation")
    agent = Agent(d)
    old = agent("thread_tests", thread=thread)
    agent.end()

    def ran():
        """It takes none of the agent's runs, and neither the request nor its
        own result changes. This boot builds nothing, and the result says so."""
        agent = Agent(d)
        newest = lambda: max(agent("thread_tests", thread=thread)["runs"], key=lambda r: r["run"])
        mine = wait(lambda: newest() if newest()["state"] not in ("building", "running") else None, "the person's run", 60)
        now = agent("thread_tests", thread=thread)
        assert mine["run"] > max(r["run"] for r in old["runs"]) and mine["revision"] == now["revision"], mine
        assert mine["program"] == "tests.slow.main" and mine["state"] == "rejected", mine
        assert now["runs_left"] == old["runs_left"] and now["review"] == old["review"], now
        print("The person's own run ended as", mine["state"], mine["verdict"], flush=True)
        d.shot("retested")
        agent.end()

    person(d, "Evening", "Test This Version", ran)
    d.click("Review These Changes...")
    d.see('"Weather   /   Review of Evening"[\\s\\S]*"tests.slow.main"[\\s\\S]*"Passed, in Evening"', 60)
    d.see('"Nothing here needs an answer[^"]*"', 60)
    # Main did not move, so the result is what was tested.
    assert "was not tested" not in d("tree")
    d.shot("review")
    print("The person opened the review of the tested revision, with its result beside it", flush=True)


def chosen(d, agent, thread):
    """A request has the last run at its revision or the one that the agent
    names, and the person sees what else did not pass there."""
    earlier = agent("thread_tests", thread=thread)["runs"][-1]
    save(agent, thread, "tests/wrong.g", WRONG)
    save(agent, thread, "tests/faulty.g", FAULT)
    one = test(agent, thread, "other.main")
    asked = agent("thread_review", thread=thread, revision=one["revision"], message="The change.")
    assert asked["run"] == one["run"], asked
    page(d, "Morning")
    d.see('"An agent asks you to review this version[\\s\\S]*other.main at that version: ')
    assert "did not pass" not in d("tree")
    test(agent, thread, "tests.wrong.main")
    # It shows also when it ran after the request.
    d.see('"Another run at that version did not pass: tests.wrong.main, Printed"[^"]*"something else"')
    last = test(agent, thread, "tests.faulty.main")
    asked = agent("thread_review", thread=thread, revision=one["revision"], message="The change.")
    assert asked["run"] == last["run"], asked
    d.see('"tests.faulty.main at that version: [^"]*"[^"]*"Another run at that version did not pass: tests.wrong.main, Printed"')
    d.shot("last")
    asked = agent("thread_review", thread=thread, revision=one["revision"], run=one["run"], message="The change.")
    assert asked["run"] == one["run"] == agent("thread_tests", thread=thread)["review"]["run"], asked
    d.see('"other.main at that version: [^"]*"[^"]*"2 other runs at that version did not pass. The last was"[^"]*"tests.faulty.main, Crashed"')
    d.shot("chosen")
    for run in earlier["run"], 1, last["run"] + 1:
        agent.refused("not the run you named", "thread_review", thread=thread, revision=one["revision"], run=run, message="no")
    assert agent("thread_tests", thread=thread)["review"]["run"] == one["run"]
    print("An agent chose the run for its request, and the page named the others that did not pass", flush=True)


def moved(d, agent, thread):
    """Main takes one branch, so the review of another has a result that nobody tested."""
    d.click("Apply Changes")
    d.see('"Main has this result[^"]*"', 60)
    # Its request is over, and the branch's later saves do not bring it back.
    page(d, "Evening")
    d.see('"Stop Tests"')
    wait(lambda: "An agent asks" not in d("tree"), "the end of the request")
    at = agent("thread_tests", thread=thread)
    assert "review" not in at and len(at["runs"]) > 1, at
    agent.refused("Main has that revision", "thread_review", thread=thread, revision=at["runs"][0]["revision"], message="again")
    agent.end()
    thread = talk(d, "Morning")
    person(d, "Morning", EDIT)
    person(d, "Morning", TEST)
    agent = Agent(d)
    save(agent, thread, "other.g", QUIET)
    r = test(agent, thread, "other.main")
    assert r["passed"], r
    agent("thread_review", thread=thread, revision=r["revision"], message="Another one.")
    chosen(d, agent, thread)
    agent.end()
    page(d, "Morning")
    d.click("Review These Changes...")
    d.see('"These tests ran in Morning[\\s\\S]*was not tested."[\\s\\S]*"other.main"[\\s\\S]*"[^"]*, in Morning"', 60)
    d.shot("moved")
    # Main gets the revision that was asked for with a later one, while the
    # branch has a save after both. Opening its review shows that.
    agent = Agent(d)
    save(agent, thread, "other.g", QUIET + "\n")
    r = test(agent, thread, "other.main")
    agent("thread_review", thread=thread, revision=r["revision"], message="The second.")
    save(agent, thread, "other.g", QUIET + "\n\n")
    page(d, "Morning")
    d.click("Review Changes...")
    d.see('"Nothing here needs an answer', 60)
    save(agent, thread, "other.g", QUIET + "\n\n\n")
    d.click("Apply Changes")
    d.see('"Main has this result', 60)
    page(d, "Morning")
    d.click("Review These Changes...")
    d.see("There is nothing to review", 30)
    wait(lambda: "An agent asks" not in d("tree"), "the end of the request")
    agent.refused("Main has that revision", "thread_review", thread=thread, revision=r["revision"], message="again")
    agent.end()
    print("A review says that its result was not tested once Main has other changes", flush=True)


def revoked(d, agent, thread):
    at = agent("thread_tests", thread=thread)["revision"]
    out = {}

    def call():
        other = Agent(d)
        out["r"] = other.ask("tools/call", {"name": "garden_thread_test", "arguments": {
            "thread": thread, "program": "tests.endless.main", "revision": at}})
        other.end()

    t = threading.Thread(target=call)
    t.start()
    running(agent, thread)
    page(d, "Evening")
    d.click("Stop Tests")
    d.see(f'"{TEST}"')
    nothing(agent, DENIED, thread, at)
    t.join(60)
    assert out["r"].get("isError") and DENIED in out["r"]["content"][0]["text"], out
    wait(lambda: "preview-" not in d("cells"), "the program's end")
    d.see('"Stopped, this version"')
    d.shot("revoked")
    agent("thread_files", thread=thread)
    print("Taking the grant back stopped the running program at once and left editing as it was", flush=True)


def restarted(d, thread):
    """Home ends during a run, which leaves no result."""
    person(d, "Evening", TEST)
    agent = Agent(d)
    at = agent("thread_tests", thread=thread)["revision"]
    t = threading.Thread(target=lambda: Agent(d).ask("tools/call", {"name": "garden_thread_test", "arguments": {
        "thread": thread, "program": "tests.endless.main", "revision": at}}), daemon=True)
    t.start()
    number = running(agent, thread)
    left = agent("thread_tests", thread=thread)["runs_left"]
    d("halt")
    d.boot()
    agent = Agent(d)

    def back():
        r = agent.ask("tools/call", {"name": "garden_thread_tests", "arguments": {"thread": thread}})
        return None if r.get("isError") else r["structuredContent"]
    now = wait(back, "the grant after a restart", 60)
    lost = next(r for r in now["runs"] if r["run"] == number)
    assert lost["state"] == "unknown" and not lost["passed"] and "not run again" in lost["text"], lost
    assert now["runs_left"] == left == 19, now
    d.outline("File Systems", "Weather")
    page(d, "Evening")
    d.see('"Result lost, this version"')
    d.shot("lost")
    print("A run whose Home ended has no result, is no failure and was not repeated", flush=True)
    return agent


def closed(d, agent, thread):
    at = agent("thread_tests", thread=thread)["revision"]
    d.click("Close...")
    d.click("Close Branch")
    d.see('"This branch is closed')
    nothing(agent, "the branch is closed", thread, at)
    branch(d, "Evening")
    new = talk(d, "Evening")
    assert new != thread
    nothing(agent, "does not let agents edit this branch", new, at)
    agent.end()
    person(d, "Evening", EDIT)
    agent = Agent(d)
    nothing(agent, DENIED, new, at)
    agent.end()
    print("A closed branch refuses, and one that takes its name has neither grant nor results", flush=True)


def ends(d, agent, thread):
    """The grant's end, Home's and the branch's."""
    files(agent, thread)
    revoked(d, agent, thread)
    agent.end()
    closed(d, restarted(d, thread), thread)


def tested(d, agent, thread):
    moves(d, agent, thread)
    agent.end()
    review(d, thread)
    moved(d, Agent(d), thread)


def one(part, profile, shots, thread):
    """Run a part on its own copy of the disk that has the grants."""
    d = project.Desktop(profile, shots)
    try:
        d.boot()
        d.outline("File Systems", "Weather")
        page(d, "Evening")
        part(d, Agent(d), thread)
        assert not re.search(r"home[^\n]*: fault", d.log()), d.log()[-3000:]
    except BaseException:
        if shots:
            d("shot", "-f", shots / f"failed-{part.__name__}.png", ok=False)
        (BUILD / f"home-tests.{part.__name__}.log").write_text(d.log())
        raise
    finally:
        d("halt", ok=False)
        d.link.unlink(missing_ok=True)


PARTS = (results, laid, tested, stops, ends)


def exercise(tmp, shots, parts):
    first = tmp / "granted"
    first.mkdir()
    d = project.Desktop(first, shots)
    try:
        d.install(None)
        thread = grant(d)
        d.halt()
    finally:
        d("halt", ok=False)
        d.link.unlink(missing_ok=True)
    copies = {part: tmp / part.__name__ for part in parts}
    for copy in copies.values():
        subprocess.run(["/bin/cp", "-cR", first, copy], check=True)
    with ThreadPoolExecutor(len(parts)) as pool:
        for done in [pool.submit(one, part, copy, shots, thread) for part, copy in copies.items()]:
            done.result()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, help="keep screenshots here")
    parser.add_argument("--part", choices=[part.__name__ for part in PARTS], help="run only this one after the grants")
    args = parser.parse_args()
    out = args.out
    if out:
        out = out.resolve()
        out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="garden-tests-") as tmp:
        exercise(Path(tmp), out, [part for part in PARTS if args.part in (None, part.__name__)])
