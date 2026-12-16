#!/usr/bin/env python3
"""Obtain checkout revisions and merge reviewed commits on a disposable Garden."""
import os
import re
import subprocess
import tempfile
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"


def update(profile):
    name = "update" + uuid.uuid4().hex[:8]

    def garden(op, *args, text=None, status=0):
        p = subprocess.run([BUILD / "garden", op, "-n", name, *args], cwd=ROOT, text=True,
                           input=text, capture_output=True, timeout=120,
                           env=dict(os.environ, GARDEN_PROFILE=str(profile)))
        assert p.returncode == status, (args, p.returncode, p.stdout, p.stderr)
        return p.stdout.strip()

    def boot():
        garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
               "_build/apps/gateway.g.bin", "_build/apps/source.bin")

    def src(*args, **kwargs):
        return garden("src", *args, **kwargs)

    def history(ref):
        return [line.split()[0] for line in src("log", ref).splitlines()]

    def checkout(title, width):
        (tree / "desk.g").write_text(f"fn title = {title}\nfn width = {width}\n")

    def obtain(message):
        src("open", "upstream", "incoming")
        src("import", "incoming", tree)
        commit = src("commit", "incoming", message)
        assert re.fullmatch("[0-9a-f]{64}", commit), commit
        src("abort", "incoming")
        return commit

    tree = profile / "checkout"
    tree.mkdir()
    mirror = profile / "mirror"
    mirror.mkdir()
    (mirror / "desk.g").write_text("fn title = 1\nfn width = 10\nfn retired = 0\n")
    boot()
    try:
        src("import", mirror)
        base = (mirror / ".base").read_bytes()
        first = history("main")[0]
        src("merge", "stable", first)
        src("open", "main", "mine")
        src("put", "mine", "desk", text="fn title = 2\nfn personal = 7\n")
        personal = src("commit", "mine", "my desk")
        src("open", "main", "draft")
        src("put", "draft", "desk", text="fn unfinished = 8\n")
        src("put", "mirror", "desk", text="fn local = 9\n")
        drafts = [src("hash", s) for s in ("draft", "mirror")]

        # An older personal profile needs its verified original release.
        # Skip an intermediate width of 11 and import the complete next tree.
        checkout(1, 12)
        (tree / ".base").write_text("unrelated metadata\n")
        src("import", "missing", tree, status=2)
        src("import", "mirror", tree, status=2)
        src("import", "draft", tree, status=2)
        src("open", "upstream", "incoming")
        src("import", "incoming", tree, status=2)
        src("abort", "incoming")
        src("merge", "upstream", first)
        src("open", "upstream", "incoming")
        (tree / "desk.g").unlink()
        src("import", "incoming", tree, status=2)
        (tree / "desk.g").write_text("fn broken =\n")
        src("import", "incoming", tree, status=1)
        assert src("hash", "incoming") == src("hash", first)
        checkout(1, 12)
        staged = src("import", "incoming", tree)
        garden("halt")
        boot()
        assert history("upstream") == [first] and src("hash", "incoming") == staged
        src("import", "incoming", tree, status=2)
        reviewed = src("commit", "incoming", "skipped a release")
        garden("halt")
        boot()
        for _ in range(2):
            src("abort", "incoming")
            src("open", "upstream", "incoming")
            assert src("import", "incoming", tree) == "unchanged " + reviewed
        src("abort", "incoming")
        assert history("upstream") == [reviewed, first]
        assert history("main")[0] == personal
        assert "width" in src("diff", first, reviewed)

        # Advance upstream after review. Only the later commit conflicts.
        checkout(3, 12)
        later = obtain("new title")
        src("merge", "main", reviewed, "update")
        merged = history("main")[0]
        for key, value in [("title", 2), ("width", 12), ("personal", 7)]:
            assert f"= {value}" in src("show", "main", "desk." + key)
        assert "retired" not in src("list", "main", "desk")
        src("merge", "main", later, "update", status=3)
        assert history("main")[0] == merged
        conflicts = src("conflicts", "update")
        assert len(conflicts.splitlines()) == 1 and "desk.title" in conflicts
        garden("halt")
        boot()
        src("import", "update", tree, status=2)
        assert src("conflicts", "update") == conflicts and history("main")[0] == merged
        assert [src("hash", s) for s in ("draft", "mirror")] == drafts
        src("put", "update", "desk", text="fn title = 4\n")
        resolved = src("commit", "update", "combine titles")
        src("commit", "draft", "finish earlier work")

        checkout(3, 13)
        newest = obtain("more space")
        src("merge", "main", newest, "update", status=2)
        src("merge", "main", newest, "next")
        assert f"update main {resolved}" in src("sessions").splitlines()
        for key, value in [("title", 4), ("width", 13), ("personal", 7), ("unfinished", 8)]:
            assert f"= {value}" in src("show", "main", "desk." + key)
        assert history("upstream") == [newest, later, reviewed, first]
        assert history("stable") == [first]
        assert src("hash", "mirror") == drafts[1] and (mirror / ".base").read_bytes() == base
        assert (tree / ".base").read_text() == "unrelated metadata\n"
        print("Reviewed revision merged. Conflict survived reboot. Updated again with the resolution open.")
    finally:
        garden("halt")
        (BUILD / (name + ".store.img")).unlink(missing_ok=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        update(Path(temp))
