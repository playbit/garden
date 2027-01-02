#!/usr/bin/env python3
"""Garden's own tracked tree becomes a project in an installed Garden. Two
branches change it apart, across an offline restart, and each comes back as a
directory with the right bytes. Both are reviewed into Main."""
from importlib import import_module
import argparse
import hashlib
from pathlib import Path
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

project = import_module("home-project")
agents = import_module("home-agents")
tests = import_module("home-tests")
BUILD, ROOT = project.BUILD, project.ROOT
sys.path.insert(0, str(ROOT / "tools"))
from blobid import base58  # noqa: E402
from desktop.recovery import wait  # noqa: E402


def tree(path):
    return {str(p.relative_to(path)): hashlib.sha256(p.read_bytes()).hexdigest() for p in path.rglob("*") if p.is_file()}


def tracked(out):
    """The files of HEAD, each symbolic link as the text it holds."""
    out.mkdir()
    archive = subprocess.run(["git", "archive", "HEAD"], cwd=ROOT, check=True, capture_output=True).stdout
    subprocess.run(["tar", "-xf", "-", "-C", out], input=archive, check=True)
    for p in list(out.rglob("*")):
        if p.is_symlink():
            text = str(p.readlink())
            p.unlink()
            p.write_text(text)


def timed(what, call):
    began = time.monotonic()
    result = call()
    print(f"{what} in {time.monotonic() - began:.1f} s", flush=True)
    return result


def tried(d, *words):
    return subprocess.Popen([BUILD / "garden", "project", "-n", d.name, "import", *words], text=True, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, env=dict(os.environ, GARDEN_PROFILE=str(d.profile)))


def refusals(d, scratch):
    """What a project cannot keep, or could not be written back, is named, and
    no project appears."""
    bad = scratch / "bad"
    bad.mkdir()
    (bad / "a.md").write_text("a")
    large = lambda p: p.write_bytes(b"x" * (0x400000 + 1))
    many = lambda p: (p.mkdir(), [(p / str(n)).write_text("") for n in range(1025)])
    for name, make in (("link", lambda p: p.symlink_to("a.md")), ("empty", lambda p: p.mkdir()), (".git", lambda p: p.mkdir()),
                       ("large", large), ("many", many)):
        make(bad / name)
        out, err = tried(d, "Bad", bad).communicate()
        assert err and name in err and not out, (name, out, err)
        p = bad / name
        shutil.rmtree(p) if p.is_dir() and not p.is_symlink() else p.unlink()
    assert '"Bad"' not in d("tree")


def small(d, scratch):
    """Files that no program names cannot stop a build, with bindings at the
    top or in src, whatever they are called and however many there are."""
    quiet = "This version has no program that opens a window."
    shape = scratch / "shape"
    shutil.copytree(ROOT / "tests/fixtures/garden_project", shape, symlinks=True)
    link = shape / "tests/fixtures/notes.md"
    text = str(link.readlink())
    link.unlink()
    link.write_text(text)
    flat = scratch / "flat"
    for n in range(1100):
        note = flat / f"notes/{n % 2}/{n}.txt"
        note.parent.mkdir(parents=True, exist_ok=True)
        note.write_text(str(n))
    (flat / ".hidden").write_text("kept")
    (flat / "mine.txt").write_text("mine")
    (flat / "bindings").write_text("G1\n")
    (flat / "app.g").write_text('const NOTE str = blob  "./mine.txt"\n\nfn main = { write NOTE }\n')
    for name, source in ("Shape", shape), ("Flat", flat):
        print(d("project", "import", name, source).strip(), flush=True)
        d.outline("File Systems", name)
        d.click("Main")
        d.see(f'"{name}   /   Main"')
        d.click("Run")
        d.see('"' + re.escape(quiet) + '"')
    print("Files that no program names did not stop a build", flush=True)
    shaped(d)


def opened(d, project, branch, *names):
    """Open a file of a branch in the text editor."""
    d.outline("File Systems", project)
    d.click(branch)
    for name in names:
        d.click(name)
    d.click("Open")


def shaped(d):
    """G in src is compared by definition, and everything else as files."""
    d.outline("File Systems", "Shape")
    d.click("Main")
    d.click("New Branch...")
    d.see('"New branch from what is saved here"')
    d.keys("Reword\n")
    d.see('"Shape   /   Reword"[\\s\\S]*"docs"')
    opened(d, "Shape", "Reword", "src", "std", "greeting.g")
    d.replace('fn hello -> str = "hello"', '"hello"', "howdy", controls=False)
    opened(d, "Shape", "Reword", "src", "tests", "greeting.txt")
    d.click("from the first revision")
    d.keys("new ")
    d.save()
    opened(d, "Shape", "Reword", "docs", "notes.md")
    d.click("No program reads this file.")
    d.keys("really ")
    d.save()
    d.outline("Reword")
    d.click("Review...")
    d.see('"Shape   /   Review of Reword"[\\s\\S]*"Nothing here needs an answer[^"]*"', 60)
    d.shot("shape")
    tree = d("tree")
    for name in "std.greeting.hello", "src/tests/greeting.txt", "docs/notes.md":
        assert f'"{name}"' in tree, name
    assert tree.count('"Changed in Reword"') == 3, tree
    d.click("Finish Review")
    d.see('"Main has this result[^"]*"', 60)
    opened(d, "Shape", "Main", "src", "std", "greeting.g")
    d.see('"howdy"|howdy')
    print("A project with its G in src was reviewed by definition", flush=True)


def long(d, scratch):
    """Garden's longest G file is changed at its end and read again."""
    source = scratch / "long"
    source.mkdir()
    text = (ROOT / "src/sys/compiler/ssa/source.g").read_bytes()
    (source / "source.g").write_bytes(text)
    first = text.decode().partition("\n")[0]
    d("project", "import", "Long", source)
    bottom = "key 125 down", "key 108 down", "key 108 up", "key 125 up"
    opened(d, "Long", "Main", "source.g")
    d.see('"This file is over 64 KiB[^"]*"')
    d.see(re.escape(first[:20]))
    d.shot("long")
    d.click(first)
    d("input", *bottom)
    d.keys("finished")
    d.save()
    d.shot("long-end")
    d.click("Close")
    wait(lambda: '"This file is over 64 KiB' not in d("tree"), "the editor to close")
    d.click("Open")
    d.click(first)
    d("input", *bottom)
    d.see('"finished"')
    print(f"A file of {len(text)} bytes was changed at its end", flush=True)


def notes(d, scratch):
    """A project needs no G. A review compares its files one by one."""
    source = scratch / "notes"
    source.mkdir()
    (source / "list.txt").write_text("milk\n")
    d("project", "import", "Notes", source)
    d.outline("File Systems", "Notes")
    d.click("Main")
    d.see('"Notes   /   Main"[\\s\\S]*"list.txt"')
    d.click("Run")
    d.see('"This version has no G files."')
    d.click("New Branch...")
    d.see('"New branch from what is saved here"')
    d.keys("Draft\n")
    d.see('"Notes   /   Draft"[\\s\\S]*"list.txt"')
    d.click("list.txt")
    d.click("Open")
    d.click("milk")
    d.keys("oat")
    d.save()
    d.outline("Draft")
    d.click("Review...")
    d.see('"Notes   /   Review of Draft"[\\s\\S]*"Changed in Draft"', 60)
    d.shot("notes")
    d.click("Finish Review")
    d.see('"Main has this result[^"]*"', 60)
    print("A project of notes alone was reviewed", flush=True)


def together(d, scratch):
    """Two imports into one project never mix, whichever of them is shown."""
    sides = []
    for side in "ab":
        source = scratch / side
        source.mkdir()
        for n in range(8):
            (source / f"{n}{side}").write_text(side)
        sides.append(tried(d, "Both", source))
    ends = [p.communicate() for p in sides]
    assert any(not p.returncode for p in sides), ends
    d.outline("File Systems", "Both")
    d.click("Main")
    d.see('"Both   /   Main"[\\s\\S]*"0[ab]"')
    names = set(re.findall(r'"(\d[ab])"', d("tree")))
    assert names in ({f"{n}a" for n in range(8)}, {f"{n}b" for n in range(8)}), names
    print("Two imports into one project did not mix", flush=True)


def export(d, thread, out, *revision):
    shutil.rmtree(out, ignore_errors=True)
    said = timed("Exported", lambda: d("thread", "export", thread, out, *revision))
    return re.search(r"revision (\w+)", said)[1]


def first(d, source, scratch):
    d.boot()
    refusals(d, scratch)
    said = timed("Imported", lambda: d("project", "import", "Weather", source))
    print(said, flush=True)
    again = d("project", "import", "Weather", source, ok=False)
    assert not again, again
    d.outline("File Systems", "Weather")
    d.see('"This project is not shared with anyone."')
    d.click("Main")
    d.see('"Weather   /   Main"[\\s\\S]*"src"')
    d.shot("main")
    print(d("cells"), flush=True)
    return re.search(r"revision (\w+)", said)[1]


def version(d, name):
    """Its page, from the project's. In the list on the left a branch's files
    can be between the two."""
    d.outline("Weather")
    d.see('"This project is not shared with anyone."')
    d.click(name)
    d.see(f'"Weather   /   {name}"')


def branch(d, name):
    """A branch of Main with a conversation that agents answer."""
    version(d, "Main")
    d.click("New Branch...")
    d.see('"New branch from what is saved here"')
    d.keys(name + "\n")
    d.see(f'"Weather   /   {name}"[\\s\\S]*"Let Agents Edit"')
    agents.write(d, "change " + name)
    agents.allow(d, name)
    agent = agents.Agent(d)
    thread = next(t["number"] for t in agent("threads")["threads"] if t["origin"] == name)
    agent.end()
    return thread


def change(d, thread, edits):
    """Save over files as an agent does, each from what it read."""
    agent = agents.Agent(d)
    for path, edit in edits.items():
        read = agent("thread_file", thread=thread, path=path)
        timed(f"Saved {path}", lambda: agent("thread_save", thread=thread, path=path, text=edit(read["text"]), revision=read["revision"]))
    agent.end()


SOURCE, ASSET, DOC = "src/tests/hello.g", "src/std/paint/blend.wgsl", "docs/running.md"


def expect(source, out, edits):
    want, got = tree(source), tree(out)
    for path, edit in edits.items():
        want[path] = hashlib.sha256(edit((source / path).read_text()).encode()).hexdigest()
    assert want == got, [p for p in set(want) | set(got) if want.get(p) != got.get(p)][:20]


def apart(d, source, scratch, base):
    """Two branches change the same files in different ways."""
    out = scratch / "out"
    one = {SOURCE: lambda t: t + "\n-- One.\n", ASSET: lambda t: t + "\n// One.\n", DOC: lambda t: t + "\nOne.\n"}
    two = {SOURCE: lambda t: "-- Two.\n" + t, DOC: lambda t: "Two.\n" + t}
    first_thread, second_thread = branch(d, "Evening"), branch(d, "Night")
    assert export(d, first_thread, out) == base
    expect(source, out, {})
    change(d, first_thread, one)
    change(d, second_thread, two)
    pinned = export(d, first_thread, out)
    expect(source, out, one)
    # The branch was made from base. It never had what the other one saved, and
    # Main as it is now (std.fs.branchview) is no revision at all.
    other = export(d, second_thread, out)
    now = (2**63 - 1).to_bytes(8, "little") + (1).to_bytes(8, "little") + bytes(16)
    for name in other, base58(now):
        r = subprocess.run([BUILD / "garden", "thread", "-n", d.name, "export", str(first_thread), scratch / "stolen", name],
                           text=True, capture_output=True, env=dict(os.environ, GARDEN_PROFILE=str(d.profile)))
        assert "no such revision" in r.stderr and not (scratch / "stolen").exists(), r
    d.halt()
    d.boot()
    d.outline("File Systems", "Weather")
    agents.page(d, "Evening")
    export(d, second_thread, out)
    expect(source, out, two)
    later = {**one, DOC: lambda t: t + "\nOne.\nLater.\n"}
    change(d, first_thread, {DOC: lambda t: t + "Later.\n"})
    assert export(d, first_thread, out) != pinned
    expect(source, out, later)
    export(d, first_thread, out, pinned)
    expect(source, out, one)
    export(d, first_thread, out, base)
    expect(source, out, {})
    print("Two branches kept their own bytes across a restart, and older revisions came back exactly", flush=True)


PROGRAM = "src/tests/await_numbers.g"


def layout(d, source):
    """A test of the tree as Git has it names no file. One that is saved in
    another layout is named where the project has it, until an agent asks for
    the standard one and saves that. The longest file goes the same way."""
    thread = branch(d, "Layout")
    tests.person(d, "Layout", tests.TEST)
    agent = agents.Agent(d)

    def run():
        r = timed("Tested", lambda: tests.test(agent, thread, "tests.await_numbers.main"))
        assert r["passed"] and r["checked"], r
        return r.get("unformatted")
    assert run() is None
    written = agent("thread_file", thread=thread, path=PROGRAM)["text"]
    agent("thread_edit", thread=thread, path=PROGRAM, old="fn main = {\n", new="fn main = {\n\n")
    assert run() == {"count": 1, "paths": [PROGRAM]}
    assert "edits" in timed("Laid out", lambda: tests.standard(agent, thread, PROGRAM, written))
    longest = max((source / "src").rglob("*.g"), key=lambda p: p.stat().st_size)
    path, text = str(longest.relative_to(source)), longest.read_text()
    assert tests.formatted(source / "src", longest.relative_to(source / "src")) == text
    odd = re.sub(r"(?m)^(fn .* = \{)$", r"\1\n", text, count=20)
    assert odd != text
    tests.save(agent, thread, path, odd)
    at = agent("thread_tests", thread=thread)["revision"]
    timed(f"Laid out the {len(text.encode())} bytes of {path}", lambda: agent("thread_layout", thread=thread, path=path, revision=at))
    assert len(tests.standard(agent, thread, path, text)["edits"]) == 20
    agent.refused("not below the folder", "thread_layout", thread=thread, path=DOC, revision=agent("thread_tests", thread=thread)["revision"])
    assert run() is None
    agent.end()
    print("A test named the one file that was not in the standard layout, and the agent put it there", flush=True)


def reviewed(d, source, scratch):
    """Both branches go into Main, one after the other. A build makes
    sys.platform, which Git does not track, so each result has an error that a
    person keeps."""
    def begin(branch, questions, *names):
        version(d, branch)
        d.click("Review...")
        timed("Compared", lambda: d.see(f'"Weather   /   Review of {branch}"[\\s\\S]*"{questions}"', 120))
        d.shot("review-" + branch)
        tree = d("tree")
        for name in names:
            assert f'"{name}"' in tree, (name, tree)

    def finish():
        d.see('"E007 [^"]*platform')
        timed("Kept the result", lambda: (d.click("Keep Result"), d.see('"Every question is answered[^"]*"', 60)))
        timed("Finished", lambda: (d.click("Finish Review"), d.see('"Main has this result[^"]*"', 60)))

    begin("Evening", "One question is open.", SOURCE + ", its comments", ASSET, DOC)
    assert d("tree").count('"Changed in Evening"') == 3
    finish()
    begin("Night", "2 questions are open.", "Changed differently in both", DOC)
    timed("Took a file from Night", lambda: (d.click("Use Night"), d.see('"One question is open."', 120)))
    finish()
    out = scratch / "out"
    export(d, branch(d, "Morning"), out)
    expect(source, out, {SOURCE: lambda t: "-- Two.\n" + t + "\n-- One.\n", ASSET: lambda t: t + "\n// One.\n", DOC: lambda t: "Two.\n" + t})
    print("Main has what two reviews decided, byte for byte", flush=True)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--out", type=Path)
    a = p.parse_args()
    with tempfile.TemporaryDirectory(prefix="garden-tree-") as t:
        t = Path(t)
        source = t / "tree"
        tracked(source)
        profile = t / "profile"
        profile.mkdir()
        d = project.Desktop(profile, a.out and a.out.resolve())
        try:
            timed("Installed", lambda: d.install(None))
            base = first(d, source, t)
            apart(d, source, t, base)
            layout(d, source)
            reviewed(d, source, t)
            small(d, t)
            long(d, t)
            notes(d, t)
            together(d, t)
        finally:
            d("halt", ok=False)
            print(d.log()[-1500:])
            d.link.unlink()


if __name__ == "__main__":
    main()
