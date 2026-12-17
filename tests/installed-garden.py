#!/usr/bin/env python3
"""Install the distributed desktop once and reopen a personal choice after a rebuild."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import uuid

from desktop.recovery import cell_records, wait

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
ENTRY = "sys.garden.main"


def exercise(profile):
    name = "install" + uuid.uuid4().hex[:8]
    env = dict(os.environ, GARDEN_PROFILE=str(profile))
    options = ["offscreen=1", "service=0", "network=0"]
    console = BUILD / (name + ".console")
    disk = BUILD / (name + ".store.img")

    def garden(op, *args, text=None, ok=True):
        r = subprocess.run([BUILD / "garden", op, "-n", name, *args], cwd=ROOT, env=env,
                           input=text, capture_output=True, text=True, timeout=600)
        assert (r.returncode == 0) == ok, (op, args, r.stdout, r.stderr)
        return r.stdout.strip() if ok else r.stderr.strip()

    def src(*args, **kwargs):
        return garden("src", *args, **kwargs)

    def head(ref):
        return src("log", ref).split()[0]

    def log():
        return console.read_text(errors="replace")

    def installed(root, first):
        ready = "init: G root ready" + (", current copied to good" if first else "")
        wait(lambda: ready in log(), "Home's first frame")
        assert f"{root} in slot current" in log(), log()
        if not first:
            assert "current copied to good" not in log(), log()
        slots = garden("roots")
        assert f"current: root {root}, attempts 0 (running)" in slots, slots
        assert f"good: root {root}, attempts 0" in slots, slots
        cells = cell_records(name)
        services = {"#system", "#system.home", "source", "#gateway", "#gpu", "#clipboard", "vault"}
        assert services <= cells.keys(), cells
        return slots

    def checkout():
        # The role line of run.sh dev, on this test's disk with the host agent off.
        garden("boot", *options, "home=0", "gateway=1", "source=2", "gpu=3", "clipboard=4", "fs=5", "llm=6",
               "_build/apps/home.g.bin", "_build/apps/gateway.g.bin", "_build/apps/source.bin",
               "_build/apps/gpu.g.bin", "_build/apps/clipboard.g.bin", "_build/apps/fs.g.bin",
               "_build/apps/llm.g.bin")
        wait(lambda: "home: on screen" in log(), "checkout Home")
        print("checkout", sorted(cell_records(name)), flush=True)

    def counter(code, n):
        assert "exited with 0" in garden("start", "-w", "100", code, "visits")
        assert f"counter: {n}\n" in log()

    shutil.copytree(ROOT / "src", profile / "src", ignore=shutil.ignore_patterns(".base"))
    with (profile / "disk.img").open("xb") as image:
        image.truncate(1 << 30)
    disk.symlink_to(profile / "disk.img")
    try:
        garden("boot", *options, "gateway=0", "source=1", "_build/apps/gateway.g.bin", "_build/apps/source.bin")
        src("import", profile / "src")
        base = (profile / "src/.base").read_text().strip()
        src("merge", "upstream", base)
        src("abort", "mirror")
        assert head("main") == head("upstream") == base
        shipped = src("hash", base, ENTRY).split()[0]
        original = (ROOT / "src/sys/garden.g").read_text()
        assert src("show", base, ENTRY).startswith(original)
        assert shipped in garden("stage", shipped)
        garden("activate", shipped)
        installed(shipped, True)
        print("confirmed", base, ENTRY, shipped, flush=True)
        garden("halt")

        checkout()
        code = src("hash", base, "tests.counter.main").split()[1]
        counter(code, 1)
        garden("input", "move 1096 744", "down left", "up left", "key 30 down", "key 30 up",
               "key 28 down", "key 28 up")
        wait(lambda: "thread 2:" in garden("thread", "list"), "checkout conversation")
        assert "Person: a" in garden("thread", "read", "2")
        blob = garden("blob", "put", "-", text="iris")
        assert garden("blob", "read", blob) == "iris"
        garden("halt")

        garden("boot", *options)
        installed(shipped, False)
        counter(code, 2)
        assert "thread 2:" not in garden("thread", "list")
        refusal = garden("blob", "read", blob, ok=False)
        assert "no blob" in refusal, refusal
        print("installed", sorted(cell_records(name)), "blob read:", refusal, flush=True)

        # Select an edit to the installed entry. Then move main past it and
        # leave a third edition uncommitted. No boot should follow either.
        def edit(edition):
            body = original.replace("  desktop.root.run", f'  print "{edition} desktop\\n"\n  desktop.root.run')
            src("put", "editor", "sys.garden", text=body)

        src("open", "main", "editor")
        edit("chosen")
        reviewed = src("commit", "editor", "My desktop")
        custom = src("hash", reviewed, ENTRY).split()[0]
        assert custom != shipped
        approval = re.search(r"if=[0-9a-f]{64}", garden("roots", custom))[0]
        assert custom in garden("stage", custom, approval)
        build, approval = re.search(r"garden: choose ([0-9a-f]{64}) (if=[0-9a-f]{64})", garden("roots")).groups()
        assert f"committed {build} for next boot" in garden("choose", build, approval)

        edit("later")
        personal = src("commit", "editor", "More work")
        edit("draft")
        draft = src("hash", "editor")
        assert draft != src("hash", personal)
        garden("halt")

        # Rebuild the image with the same foundation and compiler grants.
        subprocess.run(["gmake", "build", "-W", "_build/build-grants"], cwd=ROOT, check=True, timeout=600)
        for first in (True, False):
            garden("boot", *options)
            slots = installed(custom, first)
            assert f"build {build}" in slots.split("good:")[0], slots
            assert "chosen desktop" in log()
            assert head("upstream") == base and head("main") == personal
            assert src("hash", "editor") == draft
            assert src("hash", reviewed, ENTRY).split()[0] == custom
            assert "chosen desktop" in src("show", reviewed, ENTRY)
            assert "later desktop" in src("show", "main", ENTRY)
            assert "draft desktop" in src("show", "editor", ENTRY)
            garden("halt")
        print("reopened", custom, "at", reviewed, "with newer main and draft", flush=True)

        checkout()
        assert "Person: a" in garden("thread", "read", "2")
        assert garden("blob", "read", blob) == "iris"
        counter(code, 3)
        print("checkout conversation and blob intact, independent app shared", flush=True)
    finally:
        subprocess.run([BUILD / "garden", "halt", "-n", name], cwd=ROOT, env=env,
                       capture_output=True, timeout=30)
        disk.unlink()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        exercise(Path(directory))
