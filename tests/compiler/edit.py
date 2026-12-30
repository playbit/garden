"""One checkout built before and after an edit, for a cache or a remote builder.

python3 tests/compiler/edit.py [--out DIR]

Writes DIR/before/src and DIR/after/src, builds the roots below from each as
one batch, and checks which results the edit changes. DIR/before.json and
DIR/after.json then name every input by its SHA-256 and give for each root
the identity lang check finds and the digest of its binary, or its diagnostic.
Another builder with the same inputs must give the same digests.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile

INPUTS = Path("_build/native")
FILES = ("target.bin", "guest/sdk", "linker/runtime.bin", "seed/batch.bin")
BEFORE = """const PICTURE str = blob "11111111111111111111111111111111"

fn twice n int -> int = n * 2

-- Adds one.
fn next n int -> int = n + 1

-- The first form.
fn form n int -> int = n

-- Two types that differ only in name.
type Pair = rec a int, b int
type Couple = rec a int, b int
fn pick x T, y T, first bool -> T = if first then x else y

type Point = rec x int, y int
persist point Point

fn kept = print (cpuHz () > 0) "\\n"
fn noted = print (next 1) "\\n"
fn changed = print (twice 2) "\\n"
fn child = print "child\\n"
fn parent = { if let started = spawn prog child () then { let _ = await started } }
fn stamped = { let id = sourceof form; print id[0] "\\n" }
fn pictured = print PICTURE "\\n"
fn wrong = { let _ = 1 + "one" }
fn broken = print (twice 3) "\\n"
fn mended = print (twice "3") "\\n"
fn alike = { let p = pick (Pair { 1, 2 }) (Pair { 3, 4 }) (cpuHz () > 0); let q = pick (Pair { 5, 6 }) (Pair { 7, 8 }) (cpuHz () > 0); print p.a q.b "\\n" }
fn stored = { point.x = point.x + 1; commit point; print point.x "\\n" }
"""
EDITS = (
    ('1111"', '1112"'),
    ("n * 2", "n * 2 + 1"),
    ("-- Adds one.", "-- Adds one to n."),
    ("-- The first form.", "-- The second form."),
    ('"child\\n"', '"a child\\n"'),
    ("(twice 3)", '(twice "3")'),
    ('fn mended = print (twice "3")', "fn mended = print (twice 3)"),
    ("(Pair { 5, 6 }) (Pair { 7, 8 })", "(Couple { 5, 6 }) (Couple { 7, 8 })"),
    ("type Point = rec x int, y int\npersist point Point", "type Place = rec x int, y int\npersist point Place"),
)
# What the edit does to a root's identity and to its result. A comment in
# what a root reaches changes neither, unless the root names that source.
# lang check calls two programs the same if they differ only in which of two
# equal types they use, or in the name of a type they store. The compiler
# makes a function for each type, and keeps the name, so the bytes differ.
SAME, CHANGED, EQUAL = ("same", "same"), ("other", "other"), ("same", "other")
ROOTS = {"kept": SAME, "noted": SAME, "changed": CHANGED, "child": CHANGED, "parent": CHANGED, "stamped": CHANGED,
         "pictured": CHANGED, "wrong": SAME, "broken": CHANGED, "mended": CHANGED, "alike": EQUAL,
         "stored": EQUAL}
REFUSED = {"before": {"wrong", "mended"}, "after": {"wrong", "broken"}}


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def write(tree, text):
    tree.mkdir(parents=True)
    shutil.copy("src/prelude.g", tree)
    (tree / "app.g").write_text(text)


def swapped(directory):
    """The target inputs with the last two objects in the other order."""
    shutil.copytree(INPUTS / "linker", directory / "linker", ignore=lambda _, names: set(names) - {"runtime.bin"})
    shutil.copy(INPUTS / "target.bin", directory)
    data, objects = (INPUTS / "guest/sdk").read_bytes(), []
    while data:
        size = 4 + struct.unpack("<I", data[:4])[0]
        objects.append(data[:size])
        data = data[size:]
    (directory / "guest").mkdir()
    (directory / "guest/sdk").write_bytes(b"".join(objects[:-2] + objects[:-3:-1]))
    return directory


def build(tree, out, roots, *options):
    """The digest of each binary, or the diagnostic."""
    run = subprocess.run([sys.executable, "tools/native-build.py", "--tree", tree, "--inputs", INPUTS, "--out", out, *options,
                          *("app." + root for root in roots)], capture_output=True, text=True)
    assert run.returncode == 1, run
    result = {}
    for root in roots:
        binary = out / f"app.{root}.bin"
        result[root] = ("binary", digest(binary)) if binary.exists() else ("diagnostic", (out / f"app.{root}.err").read_text())
    return result


def identity(tree, root, path):
    """The program, its boot type and the programs it starts, or None if lang refuses it."""
    run = subprocess.run(["_build/lang", "check", tree, "app." + root, path], capture_output=True, text=True)
    return path.read_text().splitlines() if run.returncode == 0 else None


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", type=Path, help="keep the trees, results and reports in this new directory")
    args = parser.parse_args()
    after = BEFORE
    for old, new in EDITS:
        assert after.count(old) == 1, old
        after = after.replace(old, new)
    with tempfile.TemporaryDirectory(prefix="edit-", dir="_build/native") as path, ThreadPoolExecutor() as pool:
        tmp = Path(path)
        out = args.out or tmp / "kept"
        out.mkdir(parents=True)
        reports = {}
        for name, text in (("before", BEFORE), ("after", after)):
            write(out / name / "src", text)
            write(tmp / name / "a checkout elsewhere", text)
        batches = {name: pool.submit(build, out / name / "src", out / name, ROOTS) for name in REFUSED}
        # Neither the place, the order, the number of jobs nor the deadline is an input.
        again = {name: pool.submit(build, tmp / name / "a checkout elsewhere", tmp / name / "out", list(ROOTS)[::-1],
                                   "--jobs", "1", "--deadline", "90") for name in REFUSED}
        (tmp / "inputs").mkdir()
        order = pool.submit(build, out / "before/src", tmp / "order", ["kept", "wrong"], "--inputs", swapped(tmp / "inputs"))
        for name, refused in REFUSED.items():
            results = batches[name].result()
            assert results == again[name].result(), (name, results, again[name].result())
            assert {root for root, (kind, _) in results.items() if kind == "diagnostic"} == refused, results
            inputs = {file: digest(INPUTS / file) for file in FILES}
            inputs |= {f"src/{path.name}": digest(path) for path in sorted((out / name / "src").iterdir())}
            roots = {root: {"identity": identity(out / name / "src", root, tmp / "requirements"), kind: value}
                     for root, (kind, value) in results.items()}
            reports[name] = roots
            (out / f"{name}.json").write_text(json.dumps({"inputs": inputs, "roots": roots}, indent=2) + "\n")
        for root, want in ROOTS.items():
            old, new = reports["before"][root], reports["after"][root]
            got = "same" if old["identity"] == new["identity"] else "other", "same" if old == new else "other"
            assert got == want, (root, got, old, new)
        kept, wrong = (reports["before"][root] for root in ("kept", "wrong"))
        assert order.result()["wrong"][1] == wrong["diagnostic"] and order.result()["kept"][1] != kept["binary"], order.result()
        started = [line.split()[1] for line in reports["after"]["parent"]["identity"][1:]]
        assert started == [reports["after"]["child"]["identity"][0].split()[0]], reports["after"]["parent"]
    print(f"{len(ROOTS)} roots before and after an edit: {sum(want == SAME for want in ROOTS.values())} results kept, the others changed as expected")


if __name__ == "__main__":
    main()
