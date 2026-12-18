"""N8.1. Compare syntax before either compiler resolves names."""
from pathlib import Path
import struct
import subprocess

import lex
import test


def compare(control, result):
    # Allocation order differs. Visit the same child and sibling links.
    a = list(struct.iter_unpack("<7I", control[8:]))
    b = list(struct.iter_unpack("<7I", result[8:]))
    work = list(zip(struct.unpack_from("<II", control), struct.unpack_from("<II", result)))
    seen = set()
    while work:
        i, j = work.pop()
        if not i and not j:
            continue
        assert i and j and j not in seen and a[i][:2] == b[j][:2], (i, j, a[i], b[j])
        seen.add(j)
        work.extend(zip(a[i][2:], b[j][2:]))
    return len(seen)


def check(peer):
    path = test.BUILD / "input.g"
    for name, text in (("runtime", test.STOCK), ("edited", test.EDITED),
                       ("Hello", Path("src/tests/hello.g").read_text()),
                       ("generic", Path("tests/compiler/generic.g").read_text()),
                       ("precedence", "fn f = a || b && c == d..e | f ^ g & h << i + j * -k"),
                       ("CR", "fn f = 1;\r-- beside\nfn g = 2\n"),
                       ("CRLF", "fn f = 1;\r\n-- before\nfn g = 2\n"),
                       ("comments", "-- before\nfn f = 4; -- beside\n-- after\nfn g = f ()"),
                       ("nesting", "fn f = " + "(" * 31 + "x" + ")" * 31),
                       ("tail", "fn f = x\n-- tail\n"),
                       ("construction depth", "fn f = " + "T { " * 63 + "0" + " }" * 63),
                       ("argument depth", "fn f x " + "view " * 62 + "Pair int = 0"),
                       ("condition", "fn f = if test Pair { 1 } then 2 else 3"),
                       ("block argument", "fn f = if test { 1 } then 2 else 3"),
                       ("return", "fn f = if x then return else return 1"),
                       ("else", "fn f = if x then y -- comment\nelse z"),
                       ("ranges", "fn f = (a..b)..c == d..e"),
                       ("header assignment", "fn f = for i in if test then x = y { }"),
                       ("last definition", "fn f = x\n" * 4096)):
        path.write_text(text)
        control = subprocess.check_output([test.BUILD / "syntax", path])
        result = test.exchange(peer, struct.pack("<I", 0xfffffffe) + text.encode(), 1 << 20)
        print(name, compare(control, result), "syntax nodes")

    failures = [
        b"fn f = \xff", "fn f = \u2028",
        "fn f x " + "a" * 5000 + " = 0",
        test.EDITED.replace("src[i]", "src[i"),
        "fn f = " + "T { " * 64 + "0" + " }" * 64,
        "fn f x " + "view " * 63 + "Pair int = 0", "type Pair AA B = rec x AA, y B",
        "fn f x arr 4byte = 0", "fn f = for i in x {}.x", "fn f = loop {}[1]",
        "fn f = x[a..b..c]", "fn main = { for i in 0..x..y { } }",
        "fn f = a == b..c..d", "fn f = if test Pair { x; fn h = 3 } then y",
        "fn f = Pair { 1, 2", "fn f = Pair {",
        "fn main = { let x = 0; return (x }", "fn main = {", "fn main = x..y..z",
        "fn main x bad =", "fn main = { let x = ; }", "fn main = if x 1",
        "fn Main = 1", "hello", 'fn main = "open', "fn main = 0x", "fn main = ?",
        "fn main = {" + "x;" * 11 + "let return = 0 }",
        "fn f = " + "(" * 32 + "0" + ")" * 32,
        "fn f = " + "!" * 64 + "true", "fn f = x\n" * 4097,
    ]
    for text in failures:
        data = text.encode() if isinstance(text, str) else text
        path.write_bytes(data)
        control = subprocess.run([test.BUILD / "syntax", path], capture_output=True)
        assert control.returncode == 1 and not control.stdout, text[:120]
        first = control.stderr.partition(b"\n")[0]
        result = test.exchange(peer, struct.pack("<I", 0xfffffffe) + data, 0, first,
                               diagnostic_limit=len(data) + 256)
        assert result == first, (result, first)
    print(len(failures), "first diagnostics and sites matched")


if __name__ == "__main__":
    subprocess.run(["gmake", test.BUILD / "syntax"], check=True)
    lex.main(check)
