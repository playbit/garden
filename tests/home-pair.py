#!/usr/bin/env python3
"""Agents work on two branches of a project at once, and one that is slow,
refused, stopped, interrupted or late leaves the other alone. Garden's own
agent service runs, with a stand-in for Claude Code and one for Codex that do
what this test tells them, through the tools that the service gave them. No model runs and
nothing leaves the Mac. Garden is installed and the grants given once. The
parts then run side by side, each on its own copy of that disk."""
from importlib import import_module
import argparse
from concurrent.futures import ThreadPoolExecutor
import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time

from desktop.recovery import wait

BUILD = Path(__file__).resolve().parents[1] / "_build"
TOOLS = {"threads", "thread_read", "thread_say", "thread_set", "thread_files", "thread_file", "thread_edit", "thread_save",
         "thread_tests", "thread_test", "thread_layout", "thread_test_stop", "thread_review", "src"}
EDIT, TEST = "Let Agents Edit", "Let Agents Run Tests"
ENDLESS = '''fn main = {
  print "started\\n"
  loop { select { until (monotime () + 1sec) => { } } }
}
'''


# ---- The stand-in, a process of the service's ----

def stand_in(where, argv):
    """Claude Code as far as the service knows. Each line of a socket is a
    request for the garden server of its configuration, an event to print, or
    how to end."""
    def value(flag):
        return argv[argv.index(flag) + 1]
    if argv[0] == "exec":
        prompt, server = argv[-1], codex_server(argv)
        print(json.dumps({"type": "thread.started", "thread_id": "01a2-of-codex"}), flush=True)
    else:
        prompt, server = value("-p"), json.loads(Path(value("--mcp-config")).read_text())["mcpServers"]["garden"]
    thread = int(re.search(r"thread (\d+)", prompt)[1])
    garden = subprocess.Popen([server["command"], *server["args"]], env=dict(os.environ, **server.get("env", {})),
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    n = len(list(where.glob(f"{thread}-*.json")))
    listener = socket.socket(socket.AF_UNIX)
    listener.bind(str(where / f"{thread}-{n}"))
    listener.listen(1)
    part = where / f"{thread}-{n}.part"
    part.write_text(json.dumps({"argv": argv, "pid": os.getpid(), "server": server}))
    part.rename(where / f"{thread}-{n}.json")
    lines = listener.accept()[0].makefile("rw")
    count = 0
    for line in lines:
        ask = json.loads(line)
        answer = {}
        if "method" in ask:
            count += 1
            print(json.dumps({"jsonrpc": "2.0", "id": count, **ask}), file=garden.stdin, flush=True)
            while answer.get("id") != count:
                answer = json.loads(garden.stdout.readline() or '{"id": %d, "error": "the server ended"}' % count)
        elif "event" in ask:
            try:
                print(json.dumps(ask["event"]), flush=True)
            except BrokenPipeError:  # the service ended and left this one behind
                pass
        elif "stubborn" in ask:
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
        else:
            os._exit(ask["exit"])
        print(json.dumps(answer), file=lines, flush=True)
    time.sleep(600)


def codex_server(argv):
    """The one server in codex exec's settings. Its strings and lists are JSON's too."""
    table = next(a for a in argv if a.startswith("mcp_servers."))
    assert table.startswith("mcp_servers.garden={") and "required=true" in table
    command, args, env, tools = re.fullmatch(r'mcp_servers\.garden=\{command=(".*?"),args=(\[.*?\]),env=\{(.*?)\},enabled_tools=(\[.*?\]),.*\}', table).groups()
    return {"command": json.loads(command), "args": json.loads(args), "tools": json.loads(tools),
            "env": {k: json.loads(v) for k, v in re.findall(r'(\w+)=(".*?")', env)}}


def codex(where, argv):
    """Codex's commands that the service asks before a turn. The files beside
    the stand-in say what is wrong with it."""
    if argv[:2] == ["login", "status"]:
        sys.exit((where / "signed-out").exists())
    if argv[:2] == ["debug", "models"]:
        print(json.dumps({"models": [{"slug": "old", "visibility": "list", "priority": 2}, {"slug": "best", "visibility": "list", "priority": 1,
                                      "apply_patch_tool_type": "freeform", "experimental_supported_tools": ["clock"]}]}))
    elif argv[:2] == ["debug", "prompt-input"]:
        catalog = json.loads(next(a for a in argv if a.startswith("model_catalog_json=")).partition("=")[2])
        model, = json.loads(Path(catalog).read_text())["models"]
        assert model["slug"] == "best" and not model["apply_patch_tool_type"] and not model["experimental_supported_tools"] and model["supports_search_tool"] is False, model
        assert ("--enable", "deferred_tool_world_state") in zip(argv, argv[1:]), argv
        tools = ["read_mcp_resource"] + ["exec_command"] * (where / "updated").exists()
        held = ["message_user: Ask the user questions."] + ["mcp__extra"] * (where / "updated").exists()
        print(json.dumps([{"type": "additional_tools", "tools": [{"type": "namespace", "name": "functions", "tools": [
            {"type": "custom", "name": "exec", "description": "Runs.\n" + "".join(f"\n### `{t}`\nIt does.\n" for t in tools)}]}]},
            {"type": "message", "role": "developer", "content": [{"type": "input_text", "text":
                "<tools>\nDeferred tool namespaces:\n" + "".join(f"- {h}\n" for h in held) + "</tools>"}]}]))
    else:
        stand_in(where, argv)


class Turn:
    """One run of the stand-in, as this test drives it."""

    def __init__(self, where, thread, n):
        self.thread = thread
        wait(lambda: (where / f"{thread}-{n}.json").exists(), f"turn {n} of thread {thread}", 60)
        about = json.loads((where / f"{thread}-{n}.json").read_text())
        self.argv, self.pid, self.server = about["argv"], about["pid"], about["server"]
        self.file = Path(next(a for a in self.server["args"] if a.startswith("turn=")).removeprefix("turn="))
        s = socket.socket(socket.AF_UNIX)
        s.connect(str(where / f"{thread}-{n}"))
        self.lines = s.makefile("rw")
        self.ask(method="initialize", params={"protocolVersion": "2025-06-18", "capabilities": {}})

    def ask(self, **what):
        print(json.dumps(what), file=self.lines, flush=True)
        return json.loads(self.lines.readline())

    def call(self, tool, **args):
        if self.argv[0] == "exec":
            self.event(type="item.started", item={"type": "mcp_tool_call", "server": "garden", "tool": "garden_" + tool, "arguments": args})
        else:
            self.event(type="assistant", message={"content": [{"type": "tool_use", "name": "mcp__garden__garden_" + tool, "input": args}]})
        return self.ask(method="tools/call", params={"name": "garden_" + tool, "arguments": args})["result"]

    def __call__(self, tool, **args):
        r = self.call(tool, thread=self.thread, **args)
        assert not r.get("isError"), (tool, args, r)
        return r.get("structuredContent")

    def refused(self, why, tool, **args):
        r = self.call(tool, **{"thread": self.thread, **args})
        assert r.get("isError") and why in r["content"][0]["text"], (why, tool, args, r)

    def event(self, **event):
        self.ask(event=event)

    def say(self, text):
        self("thread_say", text=text)

    def test(self, program="tests.word.main"):
        return self("thread_test", program=program, revision=self("thread_tests")["revision"])

    def alive(self):
        try:
            os.kill(self.pid, 0)
        except ProcessLookupError:
            return False
        return True

    def gone(self, seconds=15):
        wait(lambda: not self.alive(), f"the end of thread {self.thread}'s agent", seconds)

    def end(self, status=0):
        print(json.dumps({"exit": status}), file=self.lines, flush=True)
        self.gone()


# ---- The Garden ----

def tools():
    """The other tests' helpers, which the stand-in does without."""
    global tests, agents, project
    tests = import_module("home-tests")
    agents, project = tests.agents, tests.project


def desktop(profile, shots, where=None):
    d = project.Desktop(profile, shots)
    d.where = where
    if where:
        where.mkdir()
        for name, kind in ("claude", "--stand-in"), ("codex", "--codex"):
            harness = where / name
            harness.write_text(f"#!/bin/sh\nexec '{sys.executable}' '{Path(__file__).resolve()}' {kind} '{where}' \"$@\"\n")
            harness.chmod(0o755)
        d.env = dict(GARDEN_AGENT_HARNESS=str(where / "claude"), GARDEN_AGENT_CODEX=str(where / "codex"))
    return d


def boot(d, *extra):
    """Garden with its agent service and the stand-in, or without either."""
    options = [o for o in project.OPTIONS if not (d.where and o == "service=0")]
    d("boot", *options, project.MEMORY, *extra)
    d.see('"New Drawing[.]{3}"', 60)
    d.outline("File Systems", "Weather")


def allow(d, label, names, then=lambda: None, tab=None):
    """Press label on each branch's page, or on a tab of it, as a person, all in
    one start: a script that Bedrock replays from its start is a person's.
    With a tab then waits for what the press does, as label is also gone while
    the branch's page shows."""
    places = []
    for name in names:
        tests.page(d, name)
        places.append(d.place(d("tree"), name, True))
        if tab:
            places.append(d.place(d("tree"), tab))
            d.click(tab)
        d.see(f'"{label}"')
        places.append(d.place(d("tree"), label))
    d.halt()
    script = BUILD / (d.name + ".input")
    script.write_text("".join(f"{tests.PRESS + 2000 * i + 100 * j} {e}\n" for i, (x, y) in enumerate(places)
                              for j, e in enumerate([f"move {round(x)} {round(y)}", "down left", "up left"])))
    try:
        began = time.monotonic()
        boot(d, f"input={script.relative_to(tests.ROOT)}")
        tests.page(d, names[-1])  # which shows the branches on the left
        at = d.place(d("tree"), names[0], True)
        assert at == places[0], f"the branch is at {at} and not where the person will press, {places}"
        assert time.monotonic() - began < tests.PRESS / 1000, f"Home took {time.monotonic() - began:.0f} s to be ready for the person"
        if tab:
            d.click(tab)
        d.see(f'"{label}"')
        at = d.place(d("tree"), label)
        assert at == places[-1], f"{label} is at {at} and not where the person will press, {places}"
        for name in names:
            d.see(f'"Weather   /   {name}"', tests.PRESS / 1000 + 20)
            wait(lambda: f'"Weather   /   {name}"' in d("tree") and f'"{label}"' not in d("tree"), "the person's press on " + name,
                 tests.PRESS / 1000 + 20)
        time.sleep(1)
        then()
        d.halt()
    finally:
        script.unlink()


def install(profile, shots):
    """Three branches, each with a conversation. Agents may edit all of them
    and test two."""
    d = desktop(profile, shots)
    try:
        d.install(None)
        d.boot()
        d.outline("File Systems")
        d.click("New Project...")
        d.see('"New project on this computer"')
        d.keys("Weather\n")
        d.see('"Weather   /   Main"[\\s\\S]*"app.g"')
        for name in "Evening", "Morning", "Noon":
            tests.branch(d, name)
        allow(d, EDIT, ["Evening", "Morning", "Noon"])
        d.boot()
        d.outline("File Systems", "Weather")
        allow(d, TEST, ["Evening", "Morning"])
    finally:
        d("halt", ok=False)
        d.link.unlink(missing_ok=True)


class Talks:
    """The conversations of one Garden, by their branches."""

    def __init__(self, d):
        self.d, self.turns, self.threads = d, {}, {}

    def write(self, name, text):
        tests.page(self.d, name)
        agents.write(self.d, text)
        if name not in self.threads:
            self.threads[name] = max(int(n) for n in re.findall(r"^thread (\d+):", self.d("thread", "list"), re.M))

    def next(self, name):
        n = self.turns.get(name, 0)
        turn = Turn(self.d.where, self.threads[name], n)
        self.turns[name] = n + 1
        return turn

    def none(self, name, seconds=5):
        """The service looks every two seconds."""
        time.sleep(seconds)
        assert not (self.d.where / f"{self.threads[name]}-{self.turns.get(name, 0)}.json").exists(), f"{name} got another turn"

    def read(self, name):
        return self.d("thread", "read", self.threads[name])

    def noted(self, name, text, seconds=30):
        return wait(lambda: text in self.read(name) and self.read(name), text, seconds)


def service(d):
    out = subprocess.run(["/usr/bin/pgrep", "-f", f"garden agent -n {d.name}$"], capture_output=True, text=True).stdout.split()
    assert len(out) == 1, out
    return int(out[0])


# ---- The parts ----

def pair(d, t):
    """Two agents work at once, each on its own branch and nowhere else."""
    t.write("Evening", "say good night")
    evening = t.next("Evening")
    t.write("Morning", "say good morning")
    morning = t.next("Morning")
    t.write("Noon", "say good day")
    both = {"Evening": evening, "Morning": morning}
    assert evening.alive() and morning.alive()
    t.none("Noon")
    print("Two agents run at once, and a third conversation waits", flush=True)

    for turn, other in (evening, morning), (morning, evening):
        listed = {x["name"].removeprefix("garden_") for x in turn.ask(method="tools/list")["result"]["tools"]}
        assert listed == TOOLS, listed
        assert turn.argv[turn.argv.index("--tools") + 1] == "" and "--strict-mcp-config" in turn.argv
        assert "error" in turn.ask(method="resources/list")
        mine = turn.call("threads")["structuredContent"]["threads"]
        assert [x["number"] for x in mine] == [turn.thread], mine
        revision = other("thread_file", path="app.g")["revision"]
        for thread in other.thread, t.threads["Noon"], 0, 1:
            for tool, args in (("thread_read", {}), ("thread_say", {"text": "hello"}), ("thread_set", {"which": "name", "text": "x"}),
                               ("thread_files", {}), ("thread_file", {"path": "app.g"}),
                               ("thread_edit", {"path": "app.g", "old": "Hello", "new": "no"}),
                               ("thread_save", {"path": "app.g", "text": "no", "revision": revision}),
                               ("thread_tests", {}), ("thread_test", {"program": "app.main", "revision": revision}),
                               ("thread_layout", {"path": "app.g"}), ("thread_test_stop", {"run": 1}), ("thread_review", {"revision": revision, "message": "no"})):
                turn.refused("is another conversation", tool, **{**args, "thread": thread})
                turn.refused("is another conversation", tool, **{**args, "thread": str(thread)})
        for args in ["list", ["thread-2", "std"]], ["log", [f"thread-{other.thread}-work"]], ["diff", ["main", "thread-2"]]:
            r = turn.call("src", operation=args[0], args=args[1])
            assert r["isError"] and "reads Garden's source at main, stable or a hash" in r["content"][0]["text"], r
        r = turn.call("src", operation="list", args=["main", "std.session"])
        assert not r["isError"], r
    print("Neither agent reaches the other's conversation, files, tests or review, though both branches are open to agents", flush=True)

    for name, turn in both.items():
        turn("thread_edit", path="app.g", old='"Hello"', new=f'"Good {name.lower()}"')
        turn("thread_save", path="tests/word.g", text=f'-- run: {name}\nfn main = {{ print "{name}\\n" }}\n')
        turn("thread_save", path="tests/endless.g", text=ENDLESS)
    for name, turn in both.items():
        assert f'"Good {name.lower()}"' in turn("thread_file", path="app.g")["text"]
    d.shot("working")

    # Files of many pieces, saved on both branches of the project at once.
    with ThreadPoolExecutor(2) as pool:
        long = {name: f"-- {name} 0123456789\n" * 20000 for name in both}
        saves = [pool.submit(turn, "thread_save", path="long.txt", text=long[name]) for name, turn in both.items()]
        for save in saves:
            save.result()
    for name, turn in both.items():
        assert turn("thread_file", path="long.txt", line=20000, count=1)["text"].strip() == f"-- {name} 0123456789"
    print("Two long files were saved at once, each on its own branch", flush=True)

    # Evening's model is slow from here on. Morning goes on without it.
    r = morning.test()
    assert r["passed"] and r["text"] == "Morning\n", r
    assert morning("thread_tests")["runs_left"] == 19 and evening("thread_tests")["runs_left"] == 20
    assert not evening("thread_tests")["runs"], "a test of another branch is shown"
    morning("thread_review", revision=r["revision"], message="It says good morning.")
    morning.say("Shall it say so on Sundays too?")
    morning.end()
    noon = t.next("Noon")
    noon.refused("does not let agents run tests on this branch", "thread_test", program="app.main", revision=r["revision"])
    noon.say("I may not run tests here.")
    noon.end()
    t.write("Morning", "yes, on sundays too")
    d.shot("question")
    t.write("Evening", "and hurry")
    again = t.next("Morning")
    assert "--resume" in again.argv, again.argv
    t.none("Evening")
    assert "say good morning" in str(again("thread_read")) and "good night" not in str(again("thread_read"))
    print("While one model was slow, the other conversation asked, got its answer and went on, and a refused test held up nobody", flush=True)

    # The same program's name on both branches, one run at a time.
    with ThreadPoolExecutor(2) as pool:
        busy = pool.submit(lambda: again("thread_test", program="tests.endless.main", revision=again("thread_tests")["revision"]))
        run = wait(lambda: [x for x in agents_state(d, t.threads["Morning"]) if x["state"] == "running"], "the long test")[0]["run"]
        revision = evening("thread_tests")["revision"]
        evening.refused("another test is running", "thread_test", program="tests.word.main", revision=revision)
        evening.refused("no such run", "thread_test_stop", run=run)
        assert evening("thread_tests")["runs_left"] == 20, "a refused test took a run"
        tests.page(d, "Morning")
        d.click("Stop This Test")
        assert busy.result()["state"] == "stopped"
    r = evening.test()
    assert r["passed"] and r["text"] == "Evening\n", r
    assert evening("thread_tests")["runs_left"] == 19 and again("thread_tests")["runs_left"] == 18
    assert {x["program"] for x in again("thread_tests")["runs"]} == {"tests.word.main", "tests.endless.main"}
    assert again("thread_tests")["review"]["message"] == "It says good morning."
    print("Each branch kept its own runs, results and request for a review", flush=True)

    # What the person wrote during a turn, and its agent did not read, starts
    # the next one, though the agent answered after it.
    evening.say("It says good night.")
    evening.end()
    hurried = t.next("Evening")
    assert "and hurry" in str(hurried("thread_read"))
    # A branch keeps its turn through a new name.
    tests.page(d, "Evening")
    d.click("Rename...")
    d.see('"Rename this branch for everyone"')
    d("input", "key 125 down", "key 30 down", "key 30 up", "key 125 up")
    d.keys("Night\n")
    d.see('"Weather   /   Night"')
    hurried("thread_edit", path="app.g", old='"Good evening"', new='"Good night"')
    hurried.say("Done, quickly.")
    hurried.end()
    again.say("Also on Sundays.")
    again.end()
    t.none("Evening")
    t.none("Morning", 0)
    for name, words in ("Evening", ["It says good night.", "Done, quickly."]), ("Morning", ["on Sundays too?", "Also on Sundays."]):
        assert all(w in t.read(name) for w in words), t.read(name)
    print("A message written during a turn got the next one, and a renamed branch kept its agent", flush=True)


def agents_state(d, thread):
    agent = agents.Agent(d, thread)
    try:
        return agent("thread_tests", thread=thread)["runs"]
    finally:
        agent.end()


def stops(d, t):
    """The person stops one agent, and takes another's access away."""
    t.write("Evening", "say good night")
    evening = t.next("Evening")
    t.write("Morning", "say good morning")
    morning = t.next("Morning")
    evening("thread_edit", path="app.g", old='"Hello"', new='"Good night"')
    evening("thread_save", path="tests/endless.g", text=ENDLESS)
    evening.ask(stubborn=True)
    # What outlives the agent has the same server, as a child of it might.
    late = agents.Agent(d, evening.thread, evening.server)
    with ThreadPoolExecutor(1) as pool:
        revision = evening("thread_tests")["revision"]
        waiting = pool.submit(lambda: evening.call("thread_test", thread=evening.thread, program="tests.endless.main", revision=revision))
        wait(lambda: [x for x in agents_state(d, evening.thread) if x["state"] == "running"], "the long test")
        # A request that is on its way holds the next turn back.
        with evening.file.open() as held:
            fcntl.flock(held, fcntl.LOCK_SH)
            tests.page(d, "Evening")
            d.click("Conversation")
            d.see('"Stop"')
            d.shot("activity")
            d.click("Stop")
            d.see('"You stopped the agent here."')
            d.shot("stopped")
            assert wait(lambda: [x for x in agents_state(d, evening.thread) if x["state"] == "stopped"], "the test's end")
            assert waiting.result()["isError"] or waiting.result()["structuredContent"]["state"] == "stopped", waiting.result()
            # Home refuses by itself, also one that has no turn to ask.
            direct = agents.Agent(d, evening.thread)
            for tool, args in (("thread_edit", {"path": "app.g", "old": "Good night", "new": "late"}),
                               ("thread_test", {"program": "tests.endless.main", "revision": revision}),
                               ("thread_review", {"revision": revision, "message": "late"}),
                               ("thread_say", {"text": "late"}), ("thread_say", {"text": "late", "note": True})):
                direct.refused("stopped", tool, thread=evening.thread, **args)
            assert direct("thread_tests", thread=evening.thread)["runs_left"] == 19
            direct.end()
            agents.write(d, "say good evening")
            d.see('"Saved here. Waiting for an agent."')
            assert '"Stop"' not in d("tree"), "the stopped agent's work is shown again"
            t.none("Evening")
            late.refused("this turn is over", "thread_say", thread=evening.thread, text="late")
    after = t.next("Evening")
    assert not evening.alive(), "the next turn began beside the stopped agent"
    for tool, args in ("thread_say", {"text": "late"}), ("thread_edit", {"path": "app.g", "old": "Good night", "new": "late"}), ("thread_file", {"path": "app.g"}):
        late.refused("this turn is over", tool, thread=evening.thread, **args)
    late.end()
    assert "You stopped the agent here." in str(after("thread_read")) and "late" not in str(after("thread_read"))
    assert '"Good night"' in after("thread_file", path="app.g")["text"], "the stopped turn's save is gone"
    after.say("It says good evening now.")
    after.end()
    assert morning.alive()
    morning("thread_edit", path="app.g", old='"Hello"', new='"Good morning"')
    print("A stopped agent ended with its test, its late answers went nowhere, and the other agent worked on", flush=True)

    t.write("Evening", "once more")
    evening = t.next("Evening")
    tests.page(d, "Morning")
    d.click("Stop Agents")
    d.see(f'"{EDIT}"')
    morning.gone()
    d.shot("revoked")
    assert "Morning" not in d("thread", "list")
    evening("thread_edit", path="app.g", old='"Good night"', new='"Good evening"')
    print("An agent whose branch was closed to agents ended, and the other saved", flush=True)

    # The person writes, the agent answers and then looks only for what is
    # newer. It ends, and something else has a request of its turn on its way.
    t.write("Evening", "and at noon")
    evening.say("Done.")
    evening("thread_read", **{"from": 1000})
    with evening.file.open() as held:
        fcntl.flock(held, fcntl.LOCK_SH)
        evening.end()
        t.none("Evening")
    evening = t.next("Evening")
    assert "and at noon" in str(evening("thread_read"))
    evening.say("At noon too.")
    evening.end()
    t.none("Evening")
    print("The next turn waited for a request that outlived the agent, and got the message it had not read", flush=True)

    # Morning's turn had saved. Once agents may again, the person decides.
    d.halt()
    allowed = desktop(d.profile, d.shots)
    try:
        allowed.boot()
        allowed.outline("File Systems", "Weather")
        allow(allowed, EDIT, ["Morning"])
    finally:
        allowed("halt", ok=False)
        allowed.link.unlink(missing_ok=True)
    boot(d)
    t.noted("Morning", "The agent was interrupted before it was done.")
    t.none("Morning")
    t.write("Morning", "go on")
    morning = t.next("Morning")
    assert '"Good morning"' in morning("thread_file", path="app.g")["text"]
    morning.say("It was there already.")
    morning.end()
    print("After the access came back, nothing was done twice", flush=True)


def ends(d, t):
    """Agents and the service end when nobody asked them to."""
    t.write("Evening", "say good night")
    evening = t.next("Evening")
    t.write("Morning", "say good morning")
    morning = t.next("Morning")
    evening("thread_edit", path="app.g", old='"Hello"', new='"Good night"')
    morning("thread_file", path="app.g")
    os.kill(service(d), signal.SIGKILL)
    log = (BUILD / f"{d.name}.agent.log").open("a")
    second = subprocess.Popen([BUILD / "garden", "agent", "-n", d.name], stdout=log, stderr=log,
                              env=dict(os.environ, GARDEN_PROFILE=str(d.profile), GARDEN_AGENT_HARNESS=str(d.where / "claude"),
                                       GARDEN_AGENT_CODEX=str(d.where / "codex")))
    note = t.noted("Evening", "The agent was interrupted before it was done.")
    for turn in evening, morning:
        turn.refused("this turn is over", "thread_say", text="late")
        turn.end()
    t.none("Evening")
    again = t.next("Morning")
    assert "interrupted" not in t.read("Morning")
    again("thread_edit", path="app.g", old='"Hello"', new='"Good morning"')
    again.say("It says good morning.")
    again.end()
    assert t.read("Evening") == note
    print("A new service gave back the turn that had changed nothing and asked about the one that had", flush=True)

    # A crash after a save, and one before, in a session that is resumed.
    t.write("Morning", "say it louder")
    crash = t.next("Morning")
    assert "--resume" in crash.argv
    crash.end(1)
    fresh = t.next("Morning")
    assert "--session-id" in fresh.argv
    fresh("thread_edit", path="app.g", old='"Good morning"', new='"GOOD MORNING"')
    fresh.end(1)
    t.noted("Morning", "The agent was interrupted before it was done.")
    t.none("Morning")
    print("A crashed agent ran again only when it had changed nothing", flush=True)

    # A harness that offers more than the project's tools.
    t.write("Evening", "go on")
    more = t.next("Evening")
    more.event(type="system", subtype="init", tools=["mcp__garden__garden_thread_read"])
    more("thread_files")
    late = subprocess.run([BUILD / "garden", *evening.server["args"]], cwd=tests.ROOT, text=True, stdin=subprocess.DEVNULL, capture_output=True,
                          env=dict(os.environ, GARDEN_PROFILE=str(d.profile)), timeout=30)
    assert late.returncode and "no such turn. It is over" in late.stderr, late
    # Garden's own conversations are open to an agent of one of them, and what
    # it reads of another is no reading of its own.
    path = d.where / "turn"
    path.write_text(f"thread {more.thread}\nmessages 0\nauthor Claude\n")
    for thread, read in (morning.thread, False), (more.thread, True):
        other = agents.Agent(d, more.thread, {"args": ["mcp", "graph", f"turn={path}", "-n", d.name]})
        other("thread_read", thread=thread)
        other.end()
        assert ("\nread " in path.read_text()) == read, path.read_text()
    more.event(type="system", subtype="init", tools=["mcp__garden__garden_thread_read", "Bash"])
    more.gone()
    t.noted("Evening", "gave it tools that no conversation about a project has: Bash")
    print("An agent with a shell was ended", flush=True)

    # Garden ends in the middle of a turn.
    t.write("Evening", "go on now")
    evening = t.next("Evening")
    evening("thread_edit", path="app.g", old='"Good night"', new='"Good night, all"')
    d.halt()
    second.wait(20)
    evening.gone()
    boot(d)
    wait(lambda: t.read("Evening").count("The agent was interrupted before it was done.") == 2, "the note after the start", 60)
    t.none("Evening")
    t.write("Evening", "and now")
    evening = t.next("Evening")
    assert '"Good night, all"' in evening("thread_file", path="app.g")["text"]
    evening.say("All of it is there.")
    evening.end()
    print("A turn that Garden's end cut off was reported after the next start, and its saves were kept", flush=True)


def mixed(d, t):
    """Claude Code and Codex at once, each where the person chose it."""
    use = '"Codex can open and save the files of Morning'
    t.write("Morning", "hello")
    morning = t.next("Morning")
    morning.say("Hello.")
    morning.end()
    t.write("Morning", "say good morning")
    morning = t.next("Morning")
    assert morning.argv[0] == "-p"
    morning("thread_file", path="app.g")
    d.see('"Claude Code can open and save the files of Morning[\\s\\S]*"Use Codex"')
    d.shot("claude")
    d.halt()
    boot(d)  # so that what is open on the left is as after the next start

    # The turn had changed nothing, so each start gives it again.
    t.next("Morning")
    def chosen():
        again = t.next("Morning")
        again.gone()
        d.see('"No agent has answered this. Codex cannot open this branch[\\s\\S]*OpenAI[.]"[\\s\\S]*"Let Agents Edit"[\\s\\S]*"Use Claude Code"')
        d.shot("chosen")
        t.none("Morning")
    allow(d, "Use Codex", ["Morning"], chosen, tab="Conversation")
    print("A new provider ended the turn and both permissions of the one before", flush=True)

    boot(d)
    t.none("Morning")
    allow(d, EDIT, ["Morning"], lambda: t.next("Morning"))
    boot(d)
    morning = t.next("Morning")
    argv = morning.argv
    assert argv[:1] == ["exec"] and "--ignore-user-config" in argv and "--strict-config" in argv and argv[argv.index("-m") + 1] == "best", argv
    for setting in 'approval_policy="never"', 'sandbox_mode="read-only"', 'web_search="disabled"':
        assert setting in argv, argv
    assert {a for b, a in zip(argv, argv[1:]) if b == "--disable"} >= {"shell_tool", "unified_exec", "apps", "plugins", "multi_agent", "computer_use"}
    assert {x.removeprefix("garden_") for x in morning.server["tools"]} == TOOLS == {
        x["name"].removeprefix("garden_") for x in morning.ask(method="tools/list")["result"]["tools"]}
    t.write("Evening", "say good night")
    evening = t.next("Evening")
    assert evening.argv[0] == "-p" and evening.alive() and morning.alive()
    for turn, other in (evening, morning), (morning, evening):
        for tool, args in ("thread_read", {}), ("thread_file", {"path": "app.g"}), ("thread_say", {"text": "no"}):
            turn.refused("is another conversation", tool, **{**args, "thread": other.thread})
    morning("thread_edit", path="app.g", old='"Hello"', new='"Good morning"')
    evening("thread_edit", path="app.g", old='"Hello"', new='"Good night"')
    tests.page(d, "Morning")
    d.click("Conversation")
    d.see(use)
    d.see('"editing app.g"')
    d.shot("codex")
    morning.say("It says good morning.")
    morning.end()
    assert re.search(r"agent Codex: It says good morning", t.read("Morning")), t.read("Morning")
    print("Claude Code and Codex worked at once, each on its own branch and with the same tools", flush=True)

    # A provider that cannot answer says so, and nobody else is asked.
    for trouble, why in ("signed-out", "it is not signed in on this Mac"), ("updated", "this version has tools that Garden does not know"):
        (d.where / trouble).touch()
        t.write("Morning", "say it louder")
        t.noted("Morning", f"Codex cannot answer: {why}. Nothing was sent to it, and no other agent was asked.")
        # Home draws the note and the line at the foot, whose first lines can be the same.
        said = lambda count: wait(lambda: d("tree").count(f'"Codex cannot answer: {why}.') == count, f"{count} lines about Codex")
        said(2)
        d.shot(trouble)
        t.none("Morning")
        if trouble == "signed-out":
            (d.where / "updated").touch()
        (d.where / trouble).unlink()
    assert "may have: exec_command, mcp__extra" in (BUILD / f"{d.name}.agent.log").read_text()
    wait(lambda: d("tree").count(f'"Codex cannot answer: {why}.') == 1, "the end of the trouble at the foot", 60)
    assert evening.alive()
    evening.say("Done.")
    evening.end()
    assert "agent Claude: Done" in t.read("Evening"), t.read("Evening")
    print("Codex that was signed out, or had a tool that Garden does not know, was not used, and nobody stepped in", flush=True)

    morning = t.next("Morning")  # which gets the message once it can
    assert morning.argv[:2] == ["exec", "resume"] and morning.argv[-2] == "01a2-of-codex", morning.argv
    morning.event(type="item.started", item={"type": "command_execution", "command": "ls"})
    morning.gone()
    t.noted("Morning", "Codex used something that no conversation about a project has: command_execution")
    t.write("Morning", "again")
    morning = t.next("Morning")
    morning.event(type="turn.failed", error={"message": "You have reached your usage limit."})
    morning.end(1)
    fresh = t.next("Morning")  # the session may be one that cannot be resumed
    assert fresh.argv[1] != "resume", fresh.argv
    fresh.event(type="turn.failed", error={"message": "You have reached your usage limit."})
    fresh.end(1)
    t.noted("Morning", "It said: You have reached your usage limit.")
    t.none("Morning")
    print("Codex that ran a command was ended, and its own words say why it failed", flush=True)

    # What the person allows is for the provider that they chose.
    path = d.where / "turn"
    for provider, served in (0, False), (1, True):
        path.write_text(f"thread {morning.thread}\nmessages 1\nauthor X\nprovider {provider}\n")
        agent = agents.Agent(d, morning.thread, {"args": ["mcp", "project", f"thread={morning.thread}", f"turn={path}", "-n", d.name]})
        if served:
            agent("thread_file", thread=morning.thread, path="app.g")
        else:
            agent.refused("the person asked another agent to answer here", "thread_file", thread=morning.thread, path="app.g")
        agent.end()
    print("A tool of the provider that the person left is refused, also once the branch is open again", flush=True)

    # The other one gets the message that waits, once the person allows it.
    (d.where / "signed-out").touch()
    before = t.read("Morning").count("it is not signed in on this Mac")
    t.write("Morning", "one more")
    wait(lambda: t.read("Morning").count("it is not signed in on this Mac") == before + 1, "the note about Codex")
    d.halt()
    boot(d)
    def back():
        d.see('"No agent has answered this. Claude Code cannot open this branch')
        t.none("Morning")
    allow(d, "Use Claude Code", ["Morning"], back, tab="Conversation")
    boot(d)
    def answered():
        again = t.next("Morning")
        assert again.argv[0] == "-p" and "--resume" in again.argv, again.argv
        assert "one more" in json.dumps(again("thread_read"))
        again.say("Here it is.")
        again.end()
        assert "agent Claude: Here it is." in t.read("Morning"), t.read("Morning")
    allow(d, EDIT, ["Morning"], answered)
    print("Claude Code answered the message that Codex could not, after the person's two presses", flush=True)


PARTS = (pair, stops, ends, mixed)


def one(part, profile, shots, where):
    d = desktop(profile, shots, where)
    try:
        boot(d)
        part(d, Talks(d))
        assert not re.search(r"home[^\n]*: fault", d.log()), d.log()[-3000:]
    except BaseException:
        if shots:
            d("shot", "-f", shots / f"failed-{part.__name__}.png", ok=False)
        (BUILD / f"home-pair.{part.__name__}.log").write_text(d.log())
        shutil.copy(BUILD / f"{d.name}.agent.log", BUILD / f"home-pair.{part.__name__}.agent.log")
        raise
    finally:
        d("halt", ok=False)
        d.link.unlink(missing_ok=True)
        shutil.rmtree(BUILD / f"{d.name}.agent", ignore_errors=True)


def exercise(tmp, shots, parts, keep):
    first = keep or tmp / "granted"
    if not (first / "disk.img").exists():
        first.mkdir(exist_ok=True)
        install(first, shots)
    copies = {part: tmp / part.__name__ for part in parts}
    for copy in copies.values():
        subprocess.run(["/bin/cp", "-cR", first, copy], check=True)
    with ThreadPoolExecutor(len(parts)) as pool:
        runs = []
        for part, copy in copies.items():
            runs.append(pool.submit(one, part, copy, shots, tmp / ("h" + part.__name__)))
        for run in runs:
            run.result()


if __name__ == "__main__":
    if sys.argv[1:2] in (["--stand-in"], ["--codex"]):
        (stand_in if sys.argv[1] == "--stand-in" else codex)(Path(sys.argv[2]), sys.argv[3:])
        sys.exit()
    tools()
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, help="keep screenshots here")
    parser.add_argument("--part", choices=[part.__name__ for part in PARTS], help="run only this one after the grants")
    parser.add_argument("--granted", type=Path, help="keep the disk with the grants here, outside the repository, or use the one that is there")
    args = parser.parse_args()
    if args.out:
        args.out = args.out.resolve()
        args.out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="garden-pair-", dir="/tmp") as tmp:
        exercise(Path(tmp).resolve(), args.out, [part for part in PARTS if args.part in (None, part.__name__)],
                 args.granted and args.granted.resolve())
