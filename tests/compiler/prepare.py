"""Compare the G preparer's source records with the C graph's.

The C control imports a tree into a graph. The G preparer reads the same files
and must give the same identity for every definition, and for a root the same
records in the same order. A refused tree must have the same report.

Run after gmake native-seed. With no root, compare every definition of src and
of the compiler's own tree, small trees and each compiler test text. The compiler image builds the cell that is tested.
"""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import difflib
import importlib.util
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile
import time

import batch
import lex
import test

spec = importlib.util.spec_from_file_location("driver", "tools/native-build.py")
driver = importlib.util.module_from_spec(spec)
spec.loader.exec_module(driver)

def control(tree, roots):
    """The C graph's closure of each root, or its refusal of the tree."""
    result = []
    for root in roots:
        run = subprocess.run([test.BUILD / "snapshot", tree, root, "--source"], capture_output=True)
        if run.stderr:
            return [(2, run.stderr)]
        result.append((run.returncode, f"{root}: no such definition\n".encode() if run.returncode else run.stdout[4:]))
    return result


def prepared(peer, tree, roots, hashes=False):
    body = bytes([hashes]) + lex.unit(bytes(tree) + b"/", driver.frames(tree), *(root.encode() for root in roots))
    peer.sendall(struct.pack("<I", len(body)) + body)
    result = []
    while len(result) < len(roots):
        status, size = struct.unpack("<II", test.receive(peer, 8))
        result.append((status, test.receive(peer, size)))
        if status == 2:
            break
    return result


def records(data):
    pos = 32
    while pos < len(data):
        size, = struct.unpack_from("<I", data, pos)
        yield data[pos + 4:pos + 4 + size]
        pos += 4 + size


def name(text):
    """The first line of a stored definition that is no comment, up to its name."""
    line = next(line for line in text[1:].decode(errors="replace").splitlines() if not line.startswith("--"))
    return " ".join(line.split()[:3 if line.startswith(("raw", "scrub")) else 2])


def explain(root, want, got):
    print(f"{root}: C {want[0]} {len(want[1])} bytes, G {got[0]} {len(got[1])} bytes")
    if want[0] or got[0]:
        for label, (status, data) in (("C", want), ("G", got)):
            print(f"  {label}:", data[:400] if status else "records")
        return
    at = next((i for i, (x, y) in enumerate(zip(want[1], got[1])) if x != y), None)
    print("  first difference at", at, want[1][at - 8:at + 40], got[1][at - 8:at + 40])
    a, b = list(records(want[1])), list(records(got[1]))
    left, right = set(a) - set(b), set(b) - set(a)
    texts = [sorted(r for r in side if r[0] == 1) for side in (left, right)]
    print(f"  {len(a)} and {len(b)} records, only C {len(left)}, only G {len(right)}, texts {len(texts[0])} and {len(texts[1])}")
    named = [{name(r): r[1:].decode(errors="replace").splitlines() for r in side} for side in texts]
    print("  only C", sorted(set(named[0]) - set(named[1]))[:8], "only G", sorted(set(named[1]) - set(named[0]))[:8])
    for key in sorted(set(named[0]) & set(named[1]))[:6]:
        print("\n".join("  " + line[:300] for line in difflib.unified_diff(named[0][key], named[1][key], "C " + key, "G", n=1, lineterm="")))
    if not texts[0] and not texts[1]:
        for label, side in (("C", left), ("G", right)):
            for r in sorted((r for r in side if r[0] == 4), key=len)[:2]:
                print(f"  {label} group:", r[:600])


def session(image, action):
    """Boot the image and return what the action does with its cell."""
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="gprep-") as tmp, tempfile.TemporaryFile() as log:
        disk, path = Path(tmp) / "store", tmp + "/peer"
        with disk.open("wb") as f:
            f.truncate(driver.STORE_BYTES)
        vm = subprocess.Popen([driver.SEED / "vzrun", driver.KERNEL, image, driver.LINE, "4096", "2",
                               f"disk={disk}", f"peer={path}", "timeout=3600"], stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT,
                              env=os.environ | {"GARDEN_BOOT_PARENT": str(os.getpid())})
        try:
            with driver.connect(path, vm) as peer:
                peer.settimeout(60)
                assert test.receive(peer, 1) == b"R"
                result = action(peer)
                peer.sendall(bytes(4))
            assert vm.wait(timeout=30) == 0
        finally:
            if vm.poll() is None:
                vm.kill()
                vm.wait()
            log.seek(0)
            console = log.read().decode(errors="replace")
            if "compiler: done" not in console:
                print(console[-6000:])
        assert "compiler: done" in console
        return result


def compare(peer, tree, roots):
    want = control(tree, roots)
    start = time.monotonic()
    got = prepared(peer, tree, roots)
    print(f"{tree}: {len(roots)} roots, {time.monotonic() - start:.2f} s", flush=True)
    if tree.name in REFUSED:
        wrong = [(status, data) for status, data in got if status and data != want[0][1]
                 and not data.endswith(b": no such definition\n")]
        print(f"{tree}: C refuses the tree, G", [status for status, _ in got], wrong)
        return [status for status, _ in got] == [1, 0, 1, 0] and got[0][1] == want[0][1] and not wrong
    refused = [status for status, _ in want] == [2]
    if refused != (tree.name in BROKEN):
        print(f"{tree}: C", "refuses" if refused else "takes", "the tree", want[0][1][:600])
        return False
    bad = [(root, a, b) for root, a, b in zip(roots, want, got) if a != b]
    for root, a, b in bad[:4]:
        explain(root, a, b)
    if len(want) != len(got):
        print(f"{tree}: {len(want)} and {len(got)} answers", want[0][1][:600], got[0][1][:600])
        return False
    if bad:
        print(f"{tree}: {len(bad)} of {len(roots)} roots differ")
    return not bad


def identities(peer, tree):
    """The hash of each definition covers every record it reaches."""
    run = subprocess.run([test.BUILD / "snapshot", tree, "--identities"], check=True, capture_output=True, text=True)
    want = [line.split() for line in run.stdout.splitlines()]
    got = prepared(peer, tree, [name for _, name in want], hashes=True)
    bad = [(name, digest, data) for (digest, name), (status, data) in zip(want, got) if status or data.hex() != digest]
    print(f"{tree}: {len(want)} definitions, {len(bad)} differ", bad[:8], flush=True)
    return bool(want) and not bad and len(want) == len(got)


# Each tree is app.g and other.g beside the real prelude.
BINDINGS = {
    "labels": """type Item = rec size int, next int
fn size -> int = 1
fn next x int -> int = x
fn make size int, next int -> Item = Item { size = size, next = next size }
fn take item Item -> int = item.size
fn main = {
  let a = take { size = 2, next = 3 }
  let b = take { size = 2 }
  let c = take {}
  print a b c (size ()) (next 1)
}
""",
    "types": """const COUNT int = 4
const count int = 3
type Box = rec item T
fn str x int -> int = x
fn main = {
  let byte = 3
  let arr = 2
  let xs = buffer COUNT byte
  let ys = buffer (Box int)
  let zs = (arr 4 byte)
  let n = (opt str)
  print byte arr xs.len
}
""",
    "uses": """fn main = {
  use other other.deep
  let a = other.value + other.deep.value
  { use other.deep.more; print more.value }
  print a other.missing other.deep.missing.x (other.gone 1)
}
""",
    "used_twice": "fn main = { use other; let other = 1; print other }\nfn fine = {}\n",
    "use_missing": "fn main = { use other.nothing; print 1 }\nfn fine = {}\n",
    "cycles": """fn even n int -> bool = if n == 0 then true else odd (n - 1)
fn odd n int -> bool = if n == 0 then false else even (n - 1)
fn self n int -> int = if n == 0 then 0 else self (n - 1)
type Tree = rec value int, next opt ref Tree
fn same_a = {}
fn same_b = {}
fn main = { print (even 4) (self 2); same_a (); same_b () }
""",
    "variants": """type Shape = enum Circle size int | Square side int | Empty
fn area s Shape -> int = match s { Circle size => size; Square side => side * side; Empty => 0 }
fn main = {
  let s = other.Red
  print (area (Circle 3)) (area Empty)
  match s { other.Red | other.Green => print 1; _ => print 2 }
}
""",
    "units": """const parsec u64 = 3
fn main = {
  let parsec = 1
  print 12parsec 2@other.unit 3other.unit 1ms (monotime ()) parsec
}
""",
    "sourceof": """fn draft x = missing x
fn main = { let a = sourceof draft; let b = sourceof other.value; let p = prog fine; print a.len }
fn fine = {}
""",
    "assets": """const PINNED str = blob "11111111111111111111111111111111"
const FACE str = blob "CogtR9RT5N67wT5MxFEV4HitLD6cEHHPxHctx35rHxnL"
fn main = print FACE.len PINNED.len
""",
    "quoted": "fn `use` x int -> int = x\nfn main = print (`use` 1)\n",
    "shadow": """fn print x int = {}
fn monotime -> int = 1
fn main = { print 1; let t = monotime () }
""",
    "escape": 'fn main = print "\\q"\nfn fine = {}\n',
    "number": "fn main = print 99999999999999999999999\nfn fine = {}\n",
    "comments": """-- The header.
--

-- About main.
fn main = { -- beside
  -- inside
  print 1 -- after
}
-- tail
""",
    "order": """fn two -> int, int = 1, 2
fn each f (fn int -> int) -> int = f 1
fn main = {
  let print = 1
  assert print == 1
  inner ()
  absolute ()
  inside ()
  after ()
}
fn pair = { let print, b = two (); assert print < b }
fn inner = {
  { use other.deep; print (deep.value ()) }
  if true then { use other.deep; print (deep.value ()) }
  let a = { use other.deep; deep.value () }
  let b = each { deep => { use other; deep + other.value () } }
  use other.deep
  print a b (deep.value ())
}
fn absolute = { let other = 1; use @other.deep; print other (deep.value ()) }
fn inside = { let other = { use other; other.value () }; print other }
fn after = { let a = 1; use other; let b = other.value (); use other.deep; print a b (deep.value ()) }
fn fine = { let a = 1; let a = 2; print a }
""",
    "nearer": """type V = rec a int
type W = V
fn take w W -> int = w.a
fn main = { print (app.foo.bar ()) (foo 1) 2baz; let a = take { a = 2 } }
""",
    "unit_first": """const other u64 = 3
fn field x other.Item -> int = x.size
fn main = {
  use other
  print (other.value ()) (field (other.Item { size = 1 })) 3other.unit 4other
}
fn fine = { let c = other.Red; print other }
""",
    "used_after": "fn main = { let deep = 1; use other.deep; print deep }\nfn fine = {}\n",
    "used_inside": "fn main = { { let other = 1; use other; print other } }\nfn fine = {}\n",
    "used_for": "fn main = { use other.deep; for deep in 0..2 { print deep } }\nfn fine = {}\n",
    "used_if": "fn o -> opt int = Some 1\nfn main = { use other.deep; if let deep = o () then print deep }\nfn fine = {}\n",
    "used_arm": "fn o -> opt int = Some 1\nfn main = { use other.deep; match o () { Some deep => print deep; None => {} } }\nfn fine = {}\n",
    "used_parameter": "fn g f (fn int) = f 1\nfn main = { use other.deep; g { deep => print deep } }\nfn fine = {}\n",
    "used_it": """fn e f (fn int) = f 1
fn g f (fn) = f ()
fn main = { e { g { use it; print (it.f ()) }; print it } }
fn fine = {}
""",
    "used_as_it": """fn e f (fn int) = f 1
fn g f (fn) = f ()
fn main = { e { g { use other.it; print 1 }; print it } }
fn fine = {}
""",
    "unit_named_app": "const app u64 = 5\nfn main = { use app.nothing }\nfn fine = {}\n",
    "spaces": """fn main = {
  print (print.f ()) (monotime.f ())
  let a = print.f ()
}
fn fine = { let a = print.f () + monotime.f () }
""",
}
BINDINGS["too_long"] = "fn main = {\n  use NAME\n" + "  z.value ()\n" * 36000 + "}\nfn fine = {}\n"
LONG = "/".join(letter * 60 for letter in "abcdefg") + "/z"
# Both refuse all of such a tree with the same report.
BROKEN = {
    "syntax": "fn main = {}\nfn fine = (\n",
    "syntax_twice": "fn bad = (\nfn main = {}\nfn fine = [ 1\n",
    "token": "fn main = print \"open\nfn fine = {}\n",
    "duplicate": "fn main = {}\nfn fine = {}\nfn main = {}\n",
    "blob_file": 'const FACE str = blob "./face.bin"\nfn main = {}\n',
    "blob_id": 'const FACE str = blob "1"\nfn main = {}\n',
    "namespace": "fn deep = {}\nfn main = {}\n",
    "outside": "print 1\nfn main = {}\n",
}
# The graph refuses all of such a tree, the preparer what reaches app.main.
REFUSED = ("too_long", "used_twice", "use_missing", "used_after", "used_inside", "used_for", "used_if", "used_arm",
           "used_parameter", "used_it", "used_as_it", "unit_named_app")
OTHER = """fn value -> int = 1
const unit int = 5
type Item = rec size int
type Colour = enum Red | Green
"""


# What the compiler refuses in either form and no build can reach otherwise:
# the graph also refuses a type parameter named twice, and binds the types of
# a builtin declared outside the prelude to the prelude's.
APART = {"lang/test/err_generic_types.g", "lang/test/tree_builtins/prelude.g", "lang/test/tree_pending_builtin/prelude.g"}


def texts(peer, tmp, files):
    """Each compiler test text as app.g beside the prelude and std. C judges
    every `use` of a tree, the preparer those that a program reaches."""
    counts, bad = Counter(), []
    def reference(path):
        tree = tmp / "texts" / str(path).replace("/", ".")
        tree.mkdir(parents=True)
        for name in ("prelude.g", "std.g", "std") if b"std" in path.read_bytes() else ("prelude.g",):
            (tree / name).symlink_to(Path("src", name).resolve())
        (tree / "app.g").write_bytes(path.read_bytes())
        return path, tree, subprocess.run([test.BUILD / "snapshot", tree, "--identities"], capture_output=True)

    with ThreadPoolExecutor(4) as pool:
        references = [pool.submit(reference, path) for path in files]
    for path, tree, run in (reference.result() for reference in references):
        if run.returncode:
            names = re.findall(rb"^(?:raw |scrub )?(?:fn|type|global|persist|const) `?(\w+)", path.read_bytes(), re.M)
            got = prepared(peer, tree, ["app." + name.decode() for name in dict.fromkeys(names)] or ["app.main"])
            text, lines = run.stderr, {line for status, data in got if status for line in data.splitlines()}
            refused = got[0][0] == 2 and got[0][1] == text
            kind = "refused alike" if refused else "refused by use" if set(text.splitlines()) <= lines else "different"
        else:
            want = [line.split() for line in run.stdout.decode().splitlines()]
            got = prepared(peer, tree, [name for _, name in want], hashes=True)
            same = len(want) == len(got) and all(not status and data.hex() == digest
                                                 for (digest, _), (status, data) in zip(want, got))
            kind, text = "same" if same else "different", b""
        if kind == "different" and str(path) in APART:
            kind = "refused by the compiler"
        counts[kind] += 1
        if kind == "different":
            print(f"{path}: {kind}", text[:300], [(status, data[:200]) for status, data in got if status][:2])
        if kind == "different":
            bad.append(path)
            if not run.returncode:
                compare(peer, tree, [name for (digest, name), (status, data) in zip(want, got) if status or data.hex() != digest][:4])
    print(dict(counts), flush=True)
    return counts["same"] > 0 and not bad


def fixtures(out):
    for name, text in ({**BINDINGS, **BROKEN}).items():
        tree = out / name
        (tree / "other/deep").mkdir(parents=True)
        (tree / "prelude.g").write_bytes(Path("src/prelude.g").read_bytes())
        (tree / ("other.g" if name == "namespace" else "app.g")).write_text(text)
        if name != "namespace":
            (tree / "other.g").write_text(OTHER)
        (tree / "other/deep.g").write_text("fn value -> int = 2\n")
        (tree / "other/deep/more.g").write_text("fn value -> int = 3\n")
        if name == "nearer":
            (tree / "prelude.g").write_bytes((tree / "prelude.g").read_bytes() + b"\nfn foo x int -> int = x\nconst baz int = 7\n")
            (tree / "app").mkdir()
            for word in ("foo", "baz"):
                (tree / f"app/{word}.g").write_text("fn bar -> int = 1\n")
        if name in ("spaces", "used_it", "used_as_it"):
            (tree / "app").mkdir()
            for path in ("app/print", "app/monotime", "it", "other/it"):
                (tree / f"{path}.g").write_text("fn f -> int = 1\n")
        if name == "too_long":
            (tree / LONG).parent.mkdir(parents=True)
            (tree / f"{LONG}.g").write_text("fn value = {}\n")
            (tree / "app.g").write_text(text.replace("NAME", LONG.replace("/", ".")))
        yield tree, ["app.main", "app.fine", "app.nothing", "other.value"]


def small(peer, tmp):
    ok = []
    for tree, roots in fixtures(tmp):
        ok.append(compare(peer, tree, roots))
        if tree.name not in (*REFUSED, *BROKEN):
            ok.append(identities(peer, tree))
    return all(ok)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--tree", type=Path, default=Path("src"))
    parser.add_argument("--text", type=Path, action="append", help="only this test text")
    parser.add_argument("root", nargs="*", help="only the records of these roots of the tree")
    args = parser.parse_args()
    subprocess.run(["gmake", "-s", test.BUILD / "snapshot"], check=True)
    with tempfile.TemporaryDirectory(dir=test.BUILD) as path, ThreadPoolExecutor() as pool:
        tmp = Path(path)
        cell = "tests.compiler.prepare.main"
        batch.build(tmp / "cell", [cell])
        image = batch.image(tmp / "prepare.cpio", tmp / f"cell/{cell}.bin")
        if args.text:
            checks = [lambda peer: texts(peer, tmp, args.text)]
        elif args.root:
            checks = [lambda peer: compare(peer, args.tree, args.root)]
        else:
            files = sorted(path for top in ("lang/test", "tests/compiler") for path in Path(top).rglob("*.g")
                           if not path.name.endswith(".binary.g"))
            checks = [lambda peer: compare(peer, args.tree, ["tests.hello.main", "sys.home.main", "nothing.main"]),
                      lambda peer: identities(peer, args.tree), lambda peer: identities(peer, batch.SEED / "src"),
                      lambda peer: small(peer, tmp),
                      *(lambda peer, i=i: texts(peer, tmp, files[i::3]) for i in range(3))]
        results = [pool.submit(session, image, check) for check in checks]
        return 0 if all([result.result() for result in results]) else 1


if __name__ == "__main__":
    sys.exit(main())
