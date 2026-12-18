"""N8.1. Compare syntax before either compiler resolves names."""
from pathlib import Path
import struct
import subprocess

import lex
import test


def compare(control, result):
    # Allocation order differs. Visit the same child and sibling links.
    a = list(struct.iter_unpack("<7I", control[4:]))
    b = list(struct.iter_unpack("<7I", result[4:]))
    work = [(struct.unpack_from("<I", control)[0], struct.unpack_from("<I", result)[0])]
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
                       ("comments", "-- before\nfn f = 4; -- beside\n-- after\nfn g = f ()"),
                       ("nesting", "fn f = " + "(" * 31 + "x" + ")" * 31),
                       ("last definition", "fn f = x\n" * 4096)):
        path.write_text(text)
        control = subprocess.check_output([test.BUILD / "syntax", path])
        result = test.exchange(peer, struct.pack("<I", 0xfffffffe) + text.encode(), 1 << 20)
        print(name, compare(control, result), "syntax nodes")

    failures = [
        test.EDITED.replace("src[i]", "src[i"),
        "fn main = { let x = 0; return (x }", "fn main = {", "fn main = x..y..z",
        "fn main x bad =", "fn main = { let x = ; }", "fn main = if x 1",
        "fn Main = 1", "hello", 'fn main = "open', "fn main = 0x", "fn main = ?",
        "fn main = {" + "x;" * 11 + "let return = 0 }",
        "fn f = " + "(" * 32 + "0" + ")" * 32,
        "fn f = " + "!" * 64 + "true", "fn f = x\n" * 4097,
    ]
    for text in failures:
        path.write_text(text)
        control = subprocess.run([test.BUILD / "syntax", path], capture_output=True)
        assert control.returncode == 1 and not control.stdout, text[:120]
        first = control.stderr.decode().splitlines()[0]
        result = test.exchange(peer, struct.pack("<I", 0xfffffffe) + text.encode(), 0, first)
        assert result == first, (result, first)
    print(len(failures), "first diagnostics and sites matched")


if __name__ == "__main__":
    subprocess.run(["gmake", test.BUILD / "syntax"], check=True)
    lex.main(check)
