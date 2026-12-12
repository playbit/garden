#!/usr/bin/env python3
"""Exercise the Home namespace editor, guest builds and a targeted restart."""
from pathlib import Path
import os
import re
import runpy
import shutil
import subprocess
import sys
import tempfile
import time
import uuid

from desktop.recovery import cell_records, wait

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
sys.path.insert(0, str(ROOT / "tools/sharing"))
from home_clipboard import Clipboard


def exercise(profile):
    name = "ed" + uuid.uuid4().hex[:8]
    os.environ["GARDEN_PROFILE"] = str(profile)
    disk = profile / "disk.img"
    with disk.open("xb") as f:
        f.truncate(1024 << 20)
    link = BUILD / (name + ".store.img")
    console = BUILD / (name + ".console")
    clipboard = Clipboard(BUILD, False)

    def garden(op, *args, stdin=None):
        r = subprocess.run([BUILD / "garden", op, "-n", name, *args], cwd=ROOT,
                           input=stdin, text=True, capture_output=True, timeout=150)
        if op == "tree" and r.returncode and "Bedrock refused: -5" in r.stderr:
            return ""  # the compositor presented during the snapshot
        # A full-tree commit occupies the gateway and may outlast the
        # command's initial ping. Only retry read-only observations.
        if (op == "tree" or op == "src" and args[0] == "log") and "does not answer" in r.stderr:
            return ""
        assert r.returncode == 0, (op, args, r.stdout, r.stderr)
        return r.stdout

    def locate(label, first=False):
        pattern = (r' visible (-?[\d.]+),(-?[\d.]+) ([\d.]+)x([\d.]+) color \w+ "'
                   + re.escape(label) + '"')
        hits = re.findall(pattern, garden("tree"))
        if hits:
            x, y, w, h = map(float, hits[0 if first else -1])
            return round(x + w / 2), round(y + h / 2)

    def click(label, first=False):
        x, y = wait(lambda: locate(label, first), label)
        garden("input", f"move {x} {y}", "down left", "up left")
        time.sleep(.12)

    def replace(text):
        garden("input", "key 125 down", "key 30 down", "key 30 up", "key 125 up")
        for i in range(0, len(text), 250):
            clipboard.paste(name, text[i:i + 250])
            time.sleep(.2)
        wait(lambda: locate("Save draft"), "an edited field")

    fixture = runpy.run_path(str(ROOT / "tests/source-runtime.py"))
    tree = profile / "src"
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
    (tree / "probe.g").write_text(fixture["APP"])
    (tree / "witness.g").write_text(fixture["APP"].replace("runtime visit", "peer visit"))
    runtime = (tree / "sys/runtime.g").read_text()
    edited = runtime[:runtime.index("fn memcpy")] + fixture["EDIT"] + runtime[runtime.index("fn memset"):]
    link.symlink_to(disk)
    try:
        garden("boot", "offscreen=1", "service=0", "network=0", "compositor=0",
               "gateway=1", "source=2", "home=3", "gpu=4", "clipboard=5",
               "_build/apps/compositor.g.bin", "_build/apps/gateway.g.bin",
               "_build/apps/source.bin", "_build/apps/home.g.bin",
               "_build/apps/gpu.g.bin", "_build/apps/clipboard.g.bin")
        # A draft opened before the first import has no base commit.
        garden("src", "open", "main", "home-main")
        garden("src", "import", tree)
        for app in ("probe.main", "witness.main"):
            garden("start", garden("src", "hash", "main", app).split()[1], app + "@main")
        before = cell_records(name)
        wait(lambda: b"runtime visit 1 byte 103" in console.read_bytes(), "original copy")
        # Use only the UI for editing, building, selecting and starting.
        click("probe", first=True)
        click("Edit runtime...")
        wait(lambda: locate("Build runtime"), "runtime editor")
        replace("fn memcpy = {\n")
        click("Build runtime")
        wait(lambda: "E001" in garden("tree"), "syntax diagnostic")
        assert cell_records(name) == before
        replace(edited)
        click("Build runtime")
        click("Restart cell")
        wait(lambda: b"runtime visit 2 byte 71" in console.read_bytes(), "edited copy")
        offset = console.stat().st_size
        wait(lambda: b"peer visit 1 byte 103" in console.read_bytes()[offset:], "peer copy")
        after = cell_records(name)
        assert after["probe.main@main"] != before["probe.main@main"]
        for label in before.keys() - {"probe.main@main"}:
            assert before[label] == after[label]
        print("Home restarted only probe with its committed count and new memcpy", flush=True)

        # std.ui has children and is larger than a single field or a gateway message.
        click("Source", first=True)
        click("std")
        garden("input", "move 354 582", "wheel 0 -450")
        click("ui")
        click("Edit namespace...")
        wait(lambda: locate("Next"), "paged editor")
        comment = "-- Edited in Home."
        clipboard.paste(name, comment + "\n")
        wait(lambda: locate("Save draft"), "edited first page")
        click("Next")
        click("Previous")
        wait(lambda: locate(comment), "first page after returning")
        click("Save draft")
        wait(lambda: locate("Draft saved."), "namespace save")
        click("Commit draft...")
        click("Commit")
        wait(lambda: "Edit source in Home" in garden("src", "log", "main"), "committed namespace")
        exported = profile / "export"
        garden("src", "export", "main", exported)
        for f in tree.rglob("*.g"):
            path = f.relative_to(tree)
            expected = f.read_bytes()
            if str(path) == "std/ui.g":
                expected = (comment + "\n").encode() + expected
            assert (exported / path).read_bytes() == expected, path
        print("Only std.ui changed on main, including across pages and child namespaces", flush=True)

        click("Source", first=True)
        click("Edit prelude...")
        wait(lambda: locate("Commit draft..."), "root editor")
        clipboard.paste(name, "-- A concurrent edit must win.\n")
        wait(lambda: locate("Save draft"), "edited prelude")
        garden("src", "put", "home-main", "probe", stdin="const FRESH int = 88\n")
        click("Save draft")
        wait(lambda: "no longer matches" in garden("tree"), "stale draft refusal")
        assert garden("src", "diff", "main", "home-main").strip() == "+ probe.FRESH"
        print("Stale prelude edit refused, concurrent edit retained", flush=True)
        click("Discard edits")

        # Another draft moves the branch and edits the same definition.
        # The preview must show the work in home-main alone.
        garden("src", "open", "main", "peer")
        garden("src", "put", "peer", "probe", stdin="const PEER int = 12\nconst FRESH int = 13\n")
        garden("src", "commit", "peer", "Concurrent change")
        click("Edit prelude...")
        click("Commit draft...")
        wait(lambda: locate("Commit"), "review against draft base")
        preview = garden("tree")
        assert "+ probe.FRESH" in preview and "probe.PEER" not in preview
        click("Commit")
        wait(lambda: "pending merge" in garden("tree"), "saved merge session")
        assert "probe.FRESH" in garden("src", "conflicts", "home-main")
        click("Close")
        click("Edit prelude...")
        wait(lambda: "pending merge" in garden("tree"), "reopened merge session")
        print("Review excluded peer edits and Home reported the saved merge", flush=True)
    finally:
        try:
            if (BUILD / (name + ".pid")).exists():
                garden("halt")
        finally:
            link.unlink(missing_ok=True)
            clipboard.close()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=BUILD) as temp:
        exercise(Path(temp))
