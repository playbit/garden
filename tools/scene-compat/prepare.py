"""Prepare isolated trees in a fresh directory under _build. Run from the repository root."""
from pathlib import Path
import argparse
import re
import shutil
import subprocess

here = Path(__file__).resolve().parent
parser = argparse.ArgumentParser()
parser.add_argument("directory", type=Path)
parser.add_argument("--controls", action="store_true", help="also build the earlier comparison trees")
parser.add_argument("--exact-collections", type=Path, help="original #526 checkout at 2212d0128 for exact controls")
args = parser.parse_args()
if subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip() != "d7e5ef7cc2c04ef29f4ad525dff994bd475965d3":
    parser.error("run from the measured d7e5ef7cc worktree, using the script from this PR")
args.directory.mkdir()


def edit(file, old, new):
    text = file.read_text()
    assert text.count(old) == 1, old
    file.write_text(text.replace(old, new))


def apply(tree, patch):
    subprocess.run(["patch", "-s", "-p1", "-i", patch.resolve()], cwd=tree.parent, check=True)


def prepare(name, wire, *, compact=False, directory=False):
    tree = args.directory / name / "src"
    shutil.copytree("src", tree)
    if directory:
        for path in ("std/scene.g", "std/scene/host.g", "std/scene/store.g",
                     "std/outline.g", "std/ui/vector.g"):
            if name == "level":
                # Merged #526. Retain the measured base for unrelated programs.
                (tree / path).write_bytes(subprocess.check_output(
                    ["git", "show", f"8038a50fea51690a2fcc5ec92c5d7999448d8be4:src/{path}"]))
            else:
                shutil.copyfile(args.exact_collections / "src" / path, tree / path)
    if name in ("plain", "level"):
        apply(tree, here / "level.patch")
        if name == "plain":
            shutil.copy(here / "supplied.g", tree / "tests")
            edit(tree / "std/scene/host.g", "w.m.cell > COLLECTIONS", "w.m.cell > 0")
            shutil.copy(args.directory / "old/src/tests/probe.g", tree / "tests/probe0.g")
            for n in (1, 2):
                probe = tree / f"tests/probe{n}.g"
                shutil.copy(here / "indexed.g", probe)
                edit(probe, "MINIMUM u32 = 1", f"MINIMUM u32 = {n}")
        if name == "level":
            for test in ("open.g", "replace.g"):
                shutil.copy(here / test, tree / "tests")
        return
    if compact:
        apply(tree, here.parent / "scene-ink/ink.patch")
    if wire:
        apply(tree, here / "admission.patch")
        edit(tree / "std/scene.g", "const WIRE u32 = 2", f"const WIRE u32 = {wire}")
        shutil.copy(here / "admission.g", tree / "tests")
    if name == "wide":
        apply(tree, here / "wide.patch")
    if name == "split":
        apply(tree, here / "split.patch")
        transparent = tree / "tests/transparent.g"
        shutil.copy(tree / "tests/scene_states.g", transparent)
        edit(transparent, "  assert color 11 == C && color 12 == D && color 13 == A",
             """  assert color 11 == C && color 12 == D && color 13 == A
  look 11 scene.STATE_PRESS 0
  assert color 11 == 0 && color 12 == D
  assert store.state 0 { id = 11, state = scene.STATE_PRESS } == scene.NoReason
  assert color 11 == B && color 12 == D
  look 11 scene.STATE_PRESS C""")
    if compact or name == "lazy":
        for file in (tree / "std/ui.g", tree / "std/scene/store.g"):
            file.write_text(re.sub(r"(global (?:inks|looks|styles|stateouts) arr \d+ \S+) = arr .*",
                                   r"\1", file.read_text()))
    shutil.copy(here.parent / "scene-ink/scene_ink.g", tree / "tests")
    with (tree / "sys/home/drawings.g").open("a") as out:
        out.write("\n" + (here / "audit.g").read_text())
    probe = tree / "tests/probe.g"
    shutil.copy(here / "probe.g", probe)
    if not wire:
        edit(probe, "cell = scene.WIRE, ", "")
        edit(probe, "scene.MsgOpened", "scene.MsgInfo")
    if not compact:
        edit(probe, "present = 1", "fields = scene.STATE_COLOR")
    if not directory:
        text = probe.read_text()
        probe.write_text(text[:text.index("  let first")] +
                         "  let made = try outline.prepare path art 0\n  assert made.end <= 256\n" +
                         text[text.index("  let hash"):].replace("rowfirst = 1", "rowfirst = 0"))


prepare("old", 0)
prepare("plain", 0)
prepare("level", 0, directory=True)
if args.controls:
    prepare("lazy", 0)
    prepare("split", 0)
    prepare("gate", 2)
    prepare("ink", 3, compact=True)
    prepare("wide", 3, compact=True)
if args.exact_collections:
    prepare("dir", 5, directory=True)
    prepare("both", 4, compact=True, directory=True)
