#!/usr/bin/env python3
"""Garden's own tracked tree becomes a project in an installed Garden. Two
branches change it apart, across an offline restart, and each comes back as a
directory with the right bytes."""
from importlib import import_module
import argparse
import hashlib
from pathlib import Path
import os
import re
import shutil
import subprocess
import tempfile
import time

project = import_module("home-project")
agents = import_module("home-agents")
BUILD, ROOT = project.BUILD, project.ROOT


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


def refusals(d, scratch):
    """What a project cannot keep is named, and no project appears."""
    bad = scratch / "bad"
    (bad / "docs").mkdir(parents=True)
    (bad / "docs/a.md").write_text("a")
    for name, make in (("link", lambda p: p.symlink_to("docs/a.md")), ("empty", lambda p: p.mkdir()), (".git", lambda p: p.mkdir())):
        make(bad / name)
        r = subprocess.run([BUILD / "garden", "project", "-n", d.name, "import", "Bad", bad], text=True, capture_output=True,
                           env=dict(os.environ, GARDEN_PROFILE=str(d.profile)))
        assert r.returncode and name in r.stderr, (name, r)
        p = bad / name
        p.rmdir() if p.is_dir() and not p.is_symlink() else p.unlink()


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


def branch(d, name):
    """A branch of Main with a conversation that agents answer."""
    agents.page(d, "Main")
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


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--out", type=Path)
    p.add_argument("--package", type=Path)
    a = p.parse_args()
    with tempfile.TemporaryDirectory(prefix="garden-tree-") as t:
        t = Path(t)
        source = t / "tree"
        tracked(source)
        profile = t / "profile"
        profile.mkdir()
        d = project.Desktop(profile, a.out and a.out.resolve())
        try:
            timed("Installed", lambda: d.install(a.package))
            base = first(d, source, t)
            apart(d, source, t, base)
        finally:
            d("halt", ok=False)
            print(d.log()[-1500:])
            d.link.unlink()


if __name__ == "__main__":
    main()
