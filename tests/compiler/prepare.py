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
import random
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

HASHES, UNREAD, CERTAIN = 1, 2, 4  # of a request
APART_FROM_WHOLE = []  # what the three ways did not answer alike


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
    return ask(peer, bytes(tree) + b"/", driver.frames(tree), roots, hashes)


def ask(peer, base, frames, roots, hashes=False):
    """The answers for a whole directory. One that gives a listing or a file
    at a time has the same, and so has one that can give nothing on a guess."""
    whole = request(peer, base, frames, roots, hashes)
    for mode in UNREAD, UNREAD | CERTAIN:
        apart = request(peer, base, frames, roots, hashes | mode)
        if apart != whole:
            at = next((i for i, pair in enumerate(zip(whole, apart)) if pair[0] != pair[1]), None)
            APART_FROM_WHOLE.append((mode, roots[at or 0]))
            print("mode", mode, roots[at or 0], "whole", str(whole[at or 0])[:200], "apart", str(apart[at or 0])[:200], flush=True)
    return whole


def request(peer, base, frames, roots, how):
    body = bytes([how]) + lex.unit(base, frames, *(root.encode() for root in roots))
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


def session(image, action, log=False):
    """Boot the image and return what the action does with its cell, or the console."""
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="gprep-") as tmp, tempfile.TemporaryFile() as output:
        disk, path = Path(tmp) / "store", tmp + "/peer"
        with disk.open("wb") as f:
            f.truncate(driver.STORE_BYTES)
        vm = subprocess.Popen([driver.SEED / "vzrun", driver.KERNEL, image, driver.LINE, "2048", "2",
                               f"disk={disk}", f"peer={path}", "timeout=3600"], stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.STDOUT,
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
            output.seek(0)
            console = output.read().decode(errors="replace")
            if "compiler: done" not in console:
                print(console[-6000:])
        assert "compiler: done" in console
        return console if log else result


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
    if refused and tree.name in BROKEN:
        # Each root in the file has the graph's report. The others are as
        # they are in the tree without it.
        whole = [(status, data == want[0][1]) for status, data in got]
        print(f"{tree}: C refuses the tree, G", whole)
        return whole == ([(1, False)] * 3 + [(1, True)] if tree.name == "namespace" else [(1, True)] * 3 + [(0, False)])
    if refused:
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
    output = subprocess.check_output([test.BUILD / "snapshot", tree, "--identities"], text=True)
    want = [line.split() for line in output.splitlines()]
    got = prepared(peer, tree, [name for _, name in want], hashes=True)
    bad = [(name, digest, data) for (digest, name), (status, data) in zip(want, got) if status or data.hex() != digest]
    print(f"{tree}: {len(want)} definitions, {len(bad)} differ", bad[:8], flush=True)
    return bool(want) and not bad and len(want) == len(got)


def orders(peer, tree, count=24):
    """A few roots at random, each time in a fresh tree, have the same hashes."""
    output = subprocess.check_output([test.BUILD / "snapshot", tree, "--identities"], text=True)
    want = {name: digest for digest, name in map(str.split, output.splitlines())}
    frames, bad = driver.frames(tree), []
    for seed in range(count):
        roots = random.Random(seed).sample(sorted(want), 1 + seed % 8)
        got = ask(peer, b"", frames, roots, hashes=True)
        bad += [(seed, root) for root, (status, data) in zip(roots, got) if status or data.hex() != want[root]]
    print(f"{tree}: {count} samples of roots, {len(bad)} differ", bad[:8], flush=True)
    return not bad


def room(peer, tree):
    """Source that no root consults is not under the limits of a unit."""
    frames, roots = driver.frames(tree), ["tests.hello.main"]
    want = ask(peer, b"", frames, roots)
    lines = "".join(f"fn f{i} a int -> int = {'+'.join('a' * 20)}\n" for i in range(4000))
    more = framed({f"zoo/a{i}.g": lines for i in range(24)})
    got = ask(peer, b"", frames + more, [*roots, "zoo.a1.f2"])
    print(f"{tree}: {len(frames)} bytes and {len(more)} that no root consults", [data[:200] if status else "records" for status, data in got], flush=True)
    return got[0] == want[0] and not got[0][0] and not got[1][0]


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
# The graph refuses all of such a tree, the preparer what consults the file
# and with the same report.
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
# Revisions of one tree beside the real prelude. None removes a file. A root
# has the C graph's records, or is refused with the report. The graph reads
# the tree with the last set of files blank.
BAD = "fn bad = (\n"
E001 = b"E001 %s.bad:1 Unexpected expected an expression, got end of file\n"
VALUE = "fn value -> int = %d\n"
MAIN = "fn main = print (other.value ())\n"
DEMAND = {
    "places": [
        ({"app.g": MAIN, "other.g": VALUE % 1}, {"app.main": None, "other.value": None}, ()),
        ({"app.g": "fn main = print (other.deep.value ())\n", "other.g": None, "other/deep.g": VALUE % 2},
         {"app.main": None, "other.value": b"other.value: no such definition\n", "other.deep.value": None, "other": b"other: no such definition\n"}, ()),
        ({"app.g": "fn main = print (other.value ()) (other.deep.value ())\n", "other.g": VALUE % 1}, {"app.main": None, "other.deep.value": None}, ()),
        # A name both in a file and a directory is refused by what consults it.
        ({"app/main.g": VALUE % 1}, {"app.main": b"E028 app.main:0 Namespace main is a namespace and a definition\n", "other.value": None}, ("app.g",)),
    ],
    "prelude": [
        ({"app.g": "fn main = { print 1 1ms; let t = monotime () }\n"}, {"app.main": None, "printbytes": None}, ()),
        ({"prelude.g": BAD}, {"app.main": b"E001 bad:1 Unexpected expected an expression, got end of file\n"}, None),
        ({"prelude.g": None}, {"app.main": None}, ()),
    ],
    # A nearer namespace takes the name from a caller that nobody edited.
    "shadow": [
        ({"app.g": "fn main = print (app.inner.call ())\n", "app/inner.g": "fn call -> int = other.value ()\n", "other.g": VALUE % 1}, {"app.main": None}, ()),
        ({"app/other.g": VALUE % 2}, {"app.main": None}, ()),
        ({"app/inner/other.g": VALUE % 3}, {"app.main": None}, ()),
        ({"app/inner/other.g": BAD}, {"app.main": E001 % b"app.inner.other", "other.value": None, "app.other.value": None}, ("app/inner/other.g",)),
        ({"app/inner/other.g": None, "app/other.g": BAD}, {"app.main": E001 % b"app.other", "other.value": None}, ("app/other.g",)),
        ({"app/other.g": None}, {"app.main": None}, ()),
        # The nearer namespace has no such name. The lookup still ends there.
        ({"app/other.g": "fn another = {}\n"}, {"app.main": None}, ()),
        # It is only a directory.
        ({"app/other.g": None, "app/other/more.g": VALUE % 4}, {"app.main": None}, ()),
        ({"app/other/more.g": BAD}, {"app.main": None}, ("app/other/more.g",)),
    ],
    # app.a blocks a.B. What a walk took a.B for before it had read app.g is
    # no answer, whichever definition names it and whoever asks first.
    "guesses": [
        ({"a.g": "type B = int\nfn x = {}\n", "app.g": "fn a = {}\n", "app/inner.g": "fn f v a.B = print v\nfn g = f 7\nfn main = {\n  @a.x ()\n  g ()\n}\ntype R = rec v a.B\nfn r v R = {}\n"},
         {"app.inner.main": None, "a.x": None, "app.inner.r": None, "app.inner.f": None}, ()),
    ],
    # A kind, a parameter and a name in a file that is known look nowhere else.
    "literals": [
        ({"app.g": BAD, "app/deep.g": "fn hold v cap Memory = {}\ntype Pair A B = rec a A, b B\ntype Maybe Z = opt Z\nfn both p Pair int int = {}\n"},
         {"app.deep.hold": None, "app.deep.Pair": None, "app.deep.Maybe": None, "app.deep.both": None}, ("app.g",)),
    ],
    # The later of two definitions is the duplicate, a constructor's too.
    "twice": [
        ({"app.g": "type A = enum Red | Blue\ntype Red = int\nfn main = {}\n"}, {"app.main": b"E006 app.Red:0 Duplicate Red is defined twice\n"}, None),
        ({"app.g": "type Red = int\ntype A = enum Red | Blue\nfn main = {}\n"}, {"app.main": b"E006 app.A:0 Duplicate Red is defined twice\n"}, None),
    ],
    # Errors that no root consults, in a file beside, above and below.
    "unread": [
        ({"app.g": MAIN + "fn fine = {}\n", "other.g": VALUE % 1, "bad.g": BAD, "other/bad.g": BAD, "zoo/a/b.g": "print 1\n"},
         {"app.main": None, "bad.bad": E001 % b"bad", "app.fine": None, "other.bad.bad": E001 % b"other.bad", "app.nothing": b"app.nothing: no such definition\n", "other.value": None},
         ("bad.g", "other/bad.g", "zoo/a/b.g")),
    ],
    # The type that a brace builds is known through aliases in other files.
    "aliases": [
        ({"app.g": "fn main = { let a = d.take { a = 2 }; let b = d.both { a = 1 } { b = { a = 3 } }; print a b }\n", "a.g": "type W = b.V\n", "b.g": "type V = c.U\n",
          "c.g": "type U = rec a int\n", "d.g": "type Pair = rec b a.W\nfn take w a.W -> int = w.a\nfn both w a.W, p Pair -> int = w.a + p.b.a\n"}, {"app.main": None}, ()),
        ({"b.g": "type V = c.T\n", "c.g": "type U = rec a int\ntype T = rec a int, z int\n"}, {"app.main": None}, ()),
        ({"c.g": BAD}, {"app.main": E001 % b"c", "d.take": E001 % b"c"}, None),
    ],
    "variants": [
        ({"app.g": "fn main = { let c = other.Red; match c { other.Red => print 1; other.Blue n => print n } }\n", "other.g": "type Colour = enum Red | Blue size deep.T\n",
          "other/deep.g": "type T = int\n"}, {"app.main": None}, ()),
        ({"app/other.g": "type Colour = enum Blue size int | Red\n"}, {"app.main": None}, ()),
    ],
    "use": [
        ({"app.g": "fn main = { use other other.deep; print (value ()) (deep.value ()) (@other.value ()) }\n", "far.g": "fn main = { let other = 1; print other (@other.deep.value ()) }\n",
          "other.g": VALUE % 1, "other/deep.g": VALUE % 2}, {"app.main": None, "far.main": None}, ()),
        ({"app/other.g": VALUE % 3}, {"app.main": b"E007 app.main:1 Unresolved @app.other.deep (pending)\n", "far.main": None}, ("app.g",)),
        ({"app/other/deep.g": VALUE % 4}, {"app.main": None, "far.main": None}, ()),
        ({"app/other.g": None, "app/other/deep.g": None, "other.g": None}, {"far.main": None}, ()),
    ],
    # One group in three files, whichever member is asked for first.
    "groups": [
        ({"app.g": "fn even n int -> bool = if n == 0 then true else b.odd (n - 1)\nfn main = print (even 4)\n", "b.g": "fn odd n int -> bool = if n == 0 then false else c.again n\n",
          "c.g": "fn again n int -> bool = app.even (n - 1)\ntype Tree = rec next opt ref d.Leaf\n", "d.g": "type Leaf = rec back opt ref c.Tree\n"},
         {"c.again": None, "app.main": None, "b.odd": None, "app.even": None, "d.Leaf": None, "c.Tree": None}, ()),
        ({"d.g": BAD}, {"c.Tree": E001 % b"d", "app.main": None, "c.again": None}, ("d.g",)),
    ],
    # Comments at the two ends of files that are read after one another.
    "comments": [
        ({"app.g": "-- A head.\n\n-- About main.\nfn main = print (other.value ()) (b.value ()) -- beside\n-- under\n", "other.g": "-- Of value.\nfn value -> int = 1\n-- tail of other\n",
          "b.g": "-- first line of b\nfn value -> int = 2 -- end of b"}, {"app.main": None, "b.value": None, "other.value": None}, ()),
    ],
    "sourceof": [
        ({"app.g": "fn main = { let a = sourceof other.draft; let b = prog other.child; print a.len; if let c = spawn prog other.child () then { let _ = await c } }\n",
          "other.g": "fn draft x = missing (deep.value ())\nfn child = print (deep.value ())\n", "other/deep.g": VALUE % 2}, {"app.main": None}, ()),
        ({"other/deep.g": BAD}, {"app.main": E001 % b"other.deep"}, None),
    ],
    "children": [
        ({"app.g": "fn child n int = print n other.unit\nfn main = { if let c = spawn cell child 1 then { let _ = await c }; let t = spawn coro child 2; await t }\n", "other.g": "const unit int = 3\n"}, {"app.main": None}, ()),
    ],
    "empty": [
        ({"app.g": MAIN, "other.g": VALUE % 1, "app/other.g": "", "zoo.g": "-- no definition\n"}, {"app.main": None}, ()),
        ({"app/other.g": None, "app/other/deep/er.g": ""}, {"app.main": None}, ()),
    ],
    # No name can spell these paths, so none consults them.
    "unnamed": [
        ({"app.g": MAIN, "other.g": VALUE % 1, "Other.g": BAD, "app/9.g": BAD, "app/a-b.g": BAD, "prelude/deep.g": VALUE % 2, "x" * 70 + ".g": BAD}, {"app.main": None, "prelude.deep.value": b"prelude.deep.value: no such definition\n"}, ("prelude/deep.g", "Other.g", "app/9.g", "app/a-b.g", "x" * 70 + ".g")),
    ],
}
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


def framed(files):
    """Like native-build's frames, for a tree in memory. The order is the dict's."""
    data = bytearray()
    for path, text in files.items():
        path, text = path.encode(), text.encode()
        data += struct.pack("<II", len(path), len(text)) + path + text
        data += bytes(-len(data) % 8)
    return bytes(data)


def demand(peer, tmp):
    """What each root of each revision consults, in several orders of its roots and files."""
    bad = []
    for name, revisions in DEMAND.items():
        files, seen = {"prelude.g": Path("src/prelude.g").read_text()}, []
        for step, (edit, roots, refused) in enumerate(revisions):
            files = {path: text for path, text in {**files, **edit}.items() if text is not None}
            names = [root for root, report in roots.items() if report is None]
            want = {}
            if names:
                tree = tmp / f"demand-{name}-{step}"
                for path, text in files.items():
                    if name == "unnamed" and path in refused:
                        continue
                    (tree / path).parent.mkdir(parents=True, exist_ok=True)
                    (tree / path).write_text("" if path in refused else text)
                want = dict(zip(names, control(tree, names)))
            turns = [list(roots), list(roots)[::-1], *([root] for root in roots)]
            answers = {}
            for turn in turns:
                for data in (framed(files), framed(dict(reversed(files.items())))):
                    for root, got in zip(turn, ask(peer, b"", data, turn)):
                        report = roots[root]
                        ok = got == want.get(root) and not got[0] if report is None else got[0] and (got[1] == report or not report)
                        if not ok:
                            bad.append((name, step, turn, root))
                        answers[root] = got
            seen.append(answers)
        if name == "shadow":
            hashes = [answers["app.main"][1][:32] for answers in seen]
            if hashes[0] != hashes[5] or len({hashes[i] for i in (0, 1, 2, 6)}) != 4:
                bad.append((name, "a caller kept its records"))
        if bad and bad[-1][0] == name:
            _, step, _, root = bad[-1]
            print(name, step, root, "want", str(want.get(root, roots.get(root)))[:200], "got", str(answers.get(root))[:200])
    print(f"demand: {sum(map(len, DEMAND.values()))} revisions, {len(bad)} wrong", bad[:4], flush=True)
    return not bad


def wide(peer, tmp):
    """A long definition is not walked once for each file that it leads to. These took 16, 6 and 31 s."""
    prelude = Path("src/prelude.g").read_text()
    trees = {
        # It names 1,000 files.
        "names": {"app.g": "fn main = {\n" + "".join(f"  print (z.f{i}.v ())\n" for i in range(1000)) + "}\n",
                  **{f"z/f{i}.g": f"fn v -> int = {i}\n" for i in range(1000)}},
        # A type that it uses is an alias of an alias, in 200 files.
        "aliases": {"app.g": "fn take a z.f0.T = {}\nfn main = {\n" + "  take 1\n" * 8000 + "}\n",
                    **{f"z/f{i}.g": f"type T = z.f{i + 1}.T\n" for i in range(199)}, "z/f199.g": "type T = int\n"},
        # Each call leads to 1,000 types and then to ten files.
        "types": {"app.g": "fn main = {\n" + "  h.k 1\n" * 4000 + "}\n", "h.g": "fn k v ref t.T0 -> int = 1\n",
                  "t.g": "".join(f"type T{i} = rec n opt ref T{i + 1}\n" for i in range(1000)) + "type T1000 = rec n opt ref c0.T\n",
                  **{f"c{i}.g": f"type T = rec n opt ref c{i + 1}.T\n" for i in range(10)}, "c10.g": "type T = int\n"},
    }
    ok = True
    for name, files in trees.items():
        tree = tmp / f"wide-{name}"
        for path, text in {"prelude.g": prelude, **files}.items():
            (tree / path).parent.mkdir(parents=True, exist_ok=True)
            (tree / path).write_text(text)
        frames, took, want = driver.frames(tree), 0, control(tree, ["app.main"])
        for mode in 0, UNREAD:
            start = time.monotonic()
            got = request(peer, bytes(tree) + b"/", frames, ["app.main"], mode)
            took = max(took, time.monotonic() - start)
            same = got == want
            if not same:
                break
        print(f"wide {name}: {took:.2f} s", "" if same else "DIFFERS", str(got)[:120] if not same else "", flush=True)
        ok &= same and took < 3
    return ok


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
                      lambda peer: small(peer, tmp), lambda peer: demand(peer, tmp), lambda peer: orders(peer, args.tree),
                      lambda peer: room(peer, args.tree), lambda peer: wide(peer, tmp),
                      *(lambda peer, i=i: texts(peer, tmp, files[i::3]) for i in range(3))]
        results = [pool.submit(session, image, check) for check in checks]
        same = all([result.result() for result in results])
        print(f"a listing or a file at a time: {len(APART_FROM_WHOLE)} answers differ")
        return 0 if same and not APART_FROM_WHOLE else 1


if __name__ == "__main__":
    sys.exit(main())
