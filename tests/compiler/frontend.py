"""Compare complete raw-file and tree reports from the G frontend."""
import argparse
from collections import Counter
from pathlib import Path
import struct
import subprocess
import tempfile

import entry
import lex
import linker
import suite
import test


LIBRARY = "atomic", "display", "input", "instance", "mailbox", "clipboard/device"


def files(directory):
    # Match dir.c's breadth-first, byte-ordered directory reads.
    dirs = [directory]
    for parent in dirs:
        for path in sorted(parent.iterdir()):
            if path.name.startswith("."):
                continue
            if path.is_dir():
                yield path
                if len(path.relative_to(directory).parts) <= 8:
                    dirs.append(path)
            elif path.suffix == ".g" and not path.name.endswith(".binary.g"):
                yield path


def request(case):
    path, *root = case.args
    standalone = path.is_file()
    data = bytearray(struct.pack("<BB", standalone, not case.check_only))
    data.extend(lex.unit(root[0].encode() if root else b""))
    if standalone:
        paths = [path, Path("src/prelude.g")]
        paths.extend(Path("src/std", name + ".g") for name in
                     LIBRARY)
    else:
        paths = files(path)
    for file in paths:
        relative = file.relative_to("src" if standalone else path) if file != path else Path("prelude.g")
        if file.is_dir():
            prefix, body = bytes(relative) + b"/", b""
        else:
            prefix = b"" if relative == Path("prelude.g") else bytes(relative.with_suffix("")) + b"/"
            body = file.read_bytes()
        data.extend(lex.unit(prefix, bytes(file), body))
    return data


def regressions():
    # Vary the scope around the same input. Each check compares the
    # complete report or diagnostic stream, including the exit code.
    for name, text, root, build in (
        ("size", "fn main x buffer int = {}", None, True),
        ("globals", "".join(f"global buf{i} buffer int\n" for i in range(65)), None, False),
        ("called", "fn bad x T = { missing () }\nfn main = { bad 1 }", None, False),
        ("called_tree", "fn bad x T = { missing () }\nfn main = { bad 1 }", "", False),
        ("write", "fn main = { var x = 1; x = missing }", None, False),
        ("wrong_type", "fn main = { var x = 1; x = true }", "app.main", False),
        ("read_write", "fn main = { var x = 1; x = x + missing }", "", False),
        ("used", "fn main = { let x = 1; print x missing }", None, False),
        ("used_after", "fn main = { let x = 1; print missing x }", None, True),
        ("unused_named", "fn main = { let x = 1; print missing }", "app.main", False),
        ("unused_tree", "fn main = { let x = 1; print missing }", "", False),
        ("trailing", "fn main = { let x = 1; print missing; assert 3 }", None, False),
        ("local", "fn main = { let x = 1; print missing }", None, False),
        ("suspend", "global gxs buffer int\nfn worker = yield ()\nfn test = { let r = ref gxs[0]; "
                    "let t = spawn coro worker (); let _ = await t; print r }", "", False),
        ("result", "fn main -> int = 42", None, True),
        ("argument", "fn main x slice int = {}", None, True),
        ("generic", "fn main x T = {}", "app.main", True),
        ("message", "fn main x slice int = {}", "", False),
        ("layout", "type Bad = rec a Bad", None, False),
        ("unused", "type Bad = rec a Bad\nfn main = {}", "", False),
        ("global", "global buf buffer byte", None, False),
        ("persist", "persist foo cap Memory", None, False),
        ("qualified", "fn bad x = { @missing () }", None, False),
        ("deferred", "fn bad x T = { missing () }", None, False),
        ("long", "fn " + "a" * 65 + " = {}", None, False),
        ("variant", "type X = enum " + "A" * 65 + " | B", None, False),
        ("root", "type X = enum A | B", "app.A", False),
        ("missing", "fn main = {}", "missing", False),
        ("recovery", "fn main = { print missing; assert 3 }", None, False),
        ("order", "fn main = { assert 3; print missing }", None, True),
        ("arity", "fn foo = {}\nfn main = { foo 1 }", None, False),
        ("single", "fn foo x int = {}\nfn main = { foo () }", None, False),
        ("empty", "fn main = { use some\n }", "", False),
        # The source route has no store of a handle into an element of a buffer.
        ("handle_element", "type Ends = rec out opt wchan int, count int\nglobal ports buffer Ends\nfn put tx wchan int = {\n"
                           "  let p = ref ports[0]\n  ports[1].out = Some (clone tx)\n  ports[1] = Ends { out = Some tx }\n  p.count = 3\n}\n"
                           "fn main = { let tx, rx = channel int 1; let _ = rx; put tx }", "app.main", False),
        ("initializer", "global g int = first ()\nfn first -> int = 1\nfn twice n int, body (fn) = { print n; body (); body () }\n"
                        "fn main = twice g { print 2 }", "app.main", False),
        ("other_program", "fn twice body (fn) = { body (); body () }\nfn other = twice { print 1 }\n"
                          "fn main = { let _ = prog other; twice { print 2 } }", "app.main", False),
        ("other_order", "fn a n int -> int = n + 1\nfn b n int -> int = n + 2\nfn other = { let _ = b 1 }\n"
                        "fn c n int -> int = a n + b n\nfn main = { let _ = prog other; let _ = c 1 }", "app.main", False),
        ("other_global", "fn twice n int, f (fn int -> int) -> int = f (f n)\nglobal v int = twice 1 { it + 1 }\n"
                         "fn other = print v\nfn main = { let _ = prog other }", "app.main", False),
        ("other_coro", "fn a n int -> int = n\nfn other = { let t = spawn coro a 1; let _ = await t }\n"
                       "fn main = { let _ = prog other; let _ = a 1 }", "app.main", False),
        # An array of any length written through one of two places, and through what a record gives.
        ("array_places", "global a arr byte\nfn pick p ref arr byte, q ref arr byte, c bool -> ref arr byte = if c then p else q\n"
                         "fn main = { let c = a.len == 0; let x = pick (ref a) (ref a) c; x = encode 6 }", "app.main", False),
        ("array_read_out", "type H = rec r ref arr byte, n int\nglobal a arr byte\n"
                           "fn put p ref arr byte = { let h = H { p, 1 }; let x = h.r; x = encode 6 }\nfn main = put (ref a)", "app.main", False),
        # In an initializer too, a type in parentheses among a builtin's arguments is no value.
        ("paren_global", "type Pair A B = rec a A, b B\nglobal empty int = {\n  let xs = buffer (Pair int str)\n  xs.len\n}\n"
                         "fn main = { let _ = empty }", "", False),
        # What a block takes and gives is laid out where it is written, called or not.
        ("block_slice", 'fn ignore x T, cb (fn slice T) = { }\nfn main = ignore "x" { }', "", False),
        ("block_option", 'fn ignore x T, cb (fn opt T) = { }\nfn main = ignore "x" { }', "", False),
        ("block_result", 'fn ignore x T, cb (fn -> opt T, int) = { }\nfn main = ignore "x" { "x", 1 }', "", False),
        # A bare variant is a new value, with a stack as a construction has.
        ("bare_variant", "type Text = enum Words s arr byte | Blank\nfn empty -> Text = { yield (); Blank }\n"
                         "fn now -> Text = Blank\nfn main = { let w, r = channel Text 1; let _ = send w Blank; let _ = r; "
                         "let t = spawn coro empty; let _ = await t; let _ = now () }", None, False),
        # The default store has one writer.
        ("two_stores", "persist p int\nfn main = { print p (recordstage 1) }", "app.main", True),
        ("two_stores_initializer", "persist p int\nglobal g int = recordstage 1\nfn main = print p g", "app.main", True),
        ("unit_and_space", "const app u64 = 5\nfn main = app.f ()", "", False),
        ("used_for", "fn main = { use app; for app in 0..2 { print app } }", "", False),
        ("used_if", "fn o -> opt int = Some 1\nfn main = { use app; if let app = o () then print app }", "app.main", True),
        # A capital ends the name of a type, in a function that nothing calls too.
        ("dotted_type", "fn f x T = app.Box.a\nfn g x T = app.K 1\nconst K int = 1\nfn h x (fn) = x ()\n"
                        "fn i x T = h app.nope\nfn main = { }", "", False),
        # Nor does what stands before it: a definition, a name over two lines, or no argument.
        ("dotted_owner", "global g int\nfn f x T = g.Box.a\nfn h x int = nope. -- why\n  Box.a\nfn i x T = 1f\n"
                         "fn main = { print it.Box.a }", "", False),
        ("no_argument", "fn f b (fn) = b ()\nfn main = f { let y = it; print y }", "", False),
        # A type letter behind at is the caller's. Only what a program reaches has to be free of raw code.
        ("raw_letter", "fn main = peek 4096 1\nfn peek a int, x T = { let r = at a T; let _ = copy r; let _ = x }", "", False),
        ("raw_letter_build", "fn main = peek 4096 1\nfn peek a int, x T = { let r = at a T; let _ = copy r; let _ = x }", "app.main", True),
        ("raw_unreached", "raw fn flush = asm \"dsb ishst\"\nfn unused = flush ()\nfn main = { let _ = at 4096 int }", "app.main", True),
        # A mistake in a named type is told there, and what follows it where it stands.
        ("named_buffer", "type Q = arr 0 int\nfn main = { let c = 1; let b = buffer Q; let d = 1 }", "", False),
        ("named_raw", "type Q = arr 0 int\nfn main = { let c = 1; let b = at 4096 Q; let d = 1 }", "", False),
        # A name defined twice is not followed by what is wrong with the program.
        ("twice_no_main", "fn a = { }\nfn a = { }", None, True),
        ("twice_bad_main", "fn a = { }\nfn a = { }\nfn main -> int = 1", None, True),
        # A loop variable's printer is chosen again for each root.
        ("printed_loop", "fn main = { var b = buffer int; push b 1; f b }\nfn f x T = { for i in x { print i } }", "", False),
        # A tree tells a body where the first that calls it is checked, and a signature,
        # a type or a constant where it is first named.
        ("turn_call", "fn a -> int = z 1\nfn b -> int = true\nfn z x int -> int = true\nfn main = { }", "", False),
        ("turn_generic", "fn g x T -> int = { let y = x; true }\nfn a -> int = true\nfn b -> int = g 1\n"
                         "fn c -> int = true\nfn main = { }", "", False),
        ("turn_named", "fn a -> int = { let _ = d 1; print K; true }\nfn b -> int = true\nconst K int = nope\n"
                       "fn d x Nope -> int = 1\nfn main = { }", "", False),
        # An unresolved name in a body of one expression leaves the function to its own turn, not its caller's.
        ("turn_own", "fn a -> int = nope\nfn b -> int = true\nfn c = print (a ())\nfn main = { }", "", False),
        ("turn_global", "fn a = print nope\nglobal g int = a ()\nfn b -> int = true\nfn main = { }", "", False),
        ("turn_unchecked", "fn a = nope (prog b)\nfn b = nope", "", False),
        # What is wrong in a definition is told whatever is wrong with its name, but not what follows from it.
        ("twice_body", "fn f = { }\nfn f -> int = true\nfn g -> int = true\nfn main = { }", "", False),
        ("no_body_type", "fn f x Missing\nfn g x (B int int) -> int\ntype B A = rec x A\nfn h -> int = true\nfn main = { }", "", False),
        ("twice_parts", "fn f a int, a int -> int = nope\nfn g -> int = f 1 2\ntype P T T = rec x T, x Nope\n"
                        "type R = rec y int, y int\nfn h -> int = true\nfn main = { }", "", False),
        ("twice_parts_file", "fn f a int, a int -> int = nope\nfn g -> int = f 1 2\ntype P T T = rec x T, x Nope\n"
                             "type R = rec y int, y int\nfn h -> int = true\nfn main = { }", None, False),
        ("twice_variant", "type E = enum A x int, x int | B\ntype J = rec a Nope\nfn g -> int = true\nfn main = { }", "", False),
        ("twice_apart", "fn f x int, x int = { }\ntype P A A = rec x A\nfn main = { }", None, False),
        ("constants_used", "const B int = nope\nconst C int = 5B\nconst G int = 5f\nconst S int = 5S\nglobal g9 arr B int\n"
                           "fn f -> int = 5B\nfn g -> int = 5G + 5C\nfn h x int -> int = match x { B => 1; _ => 2 }\nfn main = { }", "", False),
        ("constants", "const A int = 1 + B\nconst B int = 1 + C\nconst C int = nope\nfn main = { print A }", "", False),
        # Roots say what storage and references do wrong, one at a time, also where a use follows from it.
        ("roots", "fn maybe -> opt wchan int = None\nfn a = { let v = match maybe () { None => 0; _ => 2 }; print v }\n"
                  "fn b = { let v = match maybe () { None => 0; _ => 2 }; print v }\nfn main = { }", "", False),
        ("roots_main", "fn maybe -> opt wchan int = None\nfn a = { let v = match maybe () { None => 0; _ => 2 }; print v }\n"
                       "fn grab m cap Memory = { let n = m; let k = m; drop n; drop k }\nfn main m cap Memory = grab m", "", False),
        ("call_statement", "fn f = { let a = 1; print a; g () }\nfn g = f ()\nfn main = { }", "", False),
        ("call_cell", "fn a w wchan int = { print 1; b w; let w2, r = channel int 1; let c = spawn cell b w2; print 1 }\n"
                      "fn b w wchan int = a w\nfn main = { }", "", False),
        ("unused_result", "fn f -> int = { let a = 1; true }\nfn main = { }", "", False),
        ("builtin_unit", "fn f -> int = 5push\nfn g -> int = 5int\nfn h -> int = 5monotime\nfn main = { }", "", False),
        ("dotted", "", "", False),
        ("depth", "", "", False),
        ("wait", Path("lang/test/err_specialized_wait.g").read_text(), "main", False),
    ):
        with tempfile.TemporaryDirectory(dir=suite.OUT) as tmp:
            tree = Path(tmp)
            path = tree / {"dotted": "some.thing.g", "depth": "a/b/c/d/e/f/g/h/i.g"}.get(name, "app.g")
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text + "\n")
            if name == "empty":
                (tree / "some.g").touch()
            args = (path,) if root is None else (path, root) if name == "wait" else (tree, root) if root else (tree,)
            control = subprocess.run(["_build/lang", "build" if build else "check", *args],
                                     text=True, capture_output=True)
            assert control.returncode in (0, 1, 2)
            yield suite.Case("unit." + name, args, check_only=not build, code=control.returncode,
                             error=control.stderr, report=control.stdout)


# Samples of the formatter and the parser. Most of their names are missing,
# and the two checkers go on differently within a statement that failed.
SAMPLES = {"conc", "expr", "fmt_boundaries", "fmt_loop_body", "prelude", "research", "stmt", "wrap"}


def pairs(home):
    """Trees of two language fixtures, each in a namespace of its own. C checks
    every definition first, then one root at a time, and stops where one fails."""
    paths = []
    for path in sorted(Path("lang/test").glob("*.g")):
        if path.stem in SAMPLES or b"\0" in path.read_bytes():
            continue
        plain = subprocess.run(["_build/lang", "check", path], capture_output=True, text=True)
        if not plain.stderr.startswith(("E001", "E002")):
            paths.append(path)
    for i, path in enumerate(paths):
        other = paths[(i + 57) % len(paths)]
        tree = home / f"{path.stem}+{other.stem}"
        for name in ("prelude", *LIBRARY):
            file = tree / ("" if name == "prelude" else "std") / (name + ".g")
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_bytes(Path("src", file.relative_to(tree)).read_bytes())
        (tree / "one.g").write_bytes(path.read_bytes())
        (tree / "two.g").write_bytes(other.read_bytes())
        p = subprocess.run(["_build/lang", "check", tree], capture_output=True, text=True)
        yield suite.Case("pair." + tree.name, (tree,), check_only=True, code=p.returncode, error=p.stderr)


def cases(project):
    for case in suite.language():
        path = case.args[0]
        if path.is_file() and not case.check_only:
            expected = suite.markers(path, "expect")
            if expected in (("ok",), ("same",)):
                yield suite.Case("check." + path.stem, (path,), check_only=True)
            else:
                case.check_only = True
        yield case
    yield from (case for case in suite.layouts() if case.code)
    yield from regressions()
    with tempfile.TemporaryDirectory() as home:
        yield from pairs(Path(home))
    if project:
        for root in ("sys.home.main", "tests.compiler.frontend.main"):
            yield suite.Case("src." + root, (Path("src"), root), check_only=True)
        yield suite.Case("src", (Path("src"),), check_only=True)


def build_driver(compiler):
    pack = entry.application(Path("src"), "tests.compiler.frontend.main", entry.inputs(test.BUILD))
    driver = test.BUILD / "frontend.bin"

    def build(peer):
        driver.write_bytes(test.exchange(peer, pack, linker.PROGRAM_MAX))

    test.session(build, parent=compiler, batch=True)
    return driver


def fixtures(names, trees, project):
    # Freeze the input while each temporary source directory still
    # exists. Diagnostics include its path, so reuse the same bytes.
    suite.OUT.mkdir(parents=True, exist_ok=True)
    missing = set(names)
    for case in cases(project):
        if trees and case.args[0].is_file():
            continue
        if names and case.name not in names:
            continue
        missing.discard(case.name)
        expected = case.code, case.error or case.report
        if case.check_only and not case.report and not case.code:
            expected = 0, subprocess.check_output(["_build/lang", "check", *case.args], text=True)
        kind = "diagnostic" if case.code else "checked" if case.check_only else "accepted"
        yield case.name, kind, request(case), expected
    assert not missing, missing


def check(peer, inputs):
    counts = Counter()
    for name, kind, data, expected in inputs:
        reply = test.exchange(peer, data, 1 << 20)
        got = reply[0], reply[1:].decode()
        # C walks the calls of a root from the last, so these come in another order.
        if "err_scrub" in name and name.startswith("pair."):
            got, expected = [(code, sorted(text.splitlines())) for code, text in (got, expected)]
        if got != expected:
            counts["different"] += 1
            print(name, "got", got, "expected", expected, flush=True)
        else:
            counts[kind] += 1
    assert counts
    print(dict(counts))
    assert not counts["different"]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cases", nargs="*")
    parser.add_argument("--trees", action="store_true", help="only check directory inputs")
    parser.add_argument("--project", action="store_true", help="include Home, the test driver and all of src")
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--compiler", type=Path, default=Path("_build/tests/compiler/frontend.g.bin"))
    source.add_argument("--selfhost", action="store_true", help="build the driver with stock3")
    args = parser.parse_args()
    inputs = list(fixtures(args.cases, args.trees, args.project))
    driver = build_driver(test.BUILD / "selfhost/stock3.bin") if args.selfhost else args.compiler
    # The full tree keeps all declarations and bodies live in one checker.
    test.session(lambda peer: check(peer, inputs),
                 parent=driver, batch=True, memory_mib=4096 if args.project else 2048)
