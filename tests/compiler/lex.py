"""N8.1. Compare raw token spans on C-built and native-built G scanners."""
from pathlib import Path
import struct
import subprocess

import linker
import source
import test

BUILD = test.BUILD
TOKENS_MAX = 2560 << 10
SOURCE_MAX = 10 << 20
EDIT_MAX = SOURCE_MAX + 2 * TOKENS_MAX


def unit(*files):
    return b"".join(struct.pack("<I", len(data)) + data for data in files)


def fixtures():
    yield "runtime", unit(test.STOCK.encode(), test.EDITED.encode())
    yield "hello", unit(Path("src/tests/hello.g").read_bytes())
    yield "generic", unit(Path("tests/compiler/generic.g").read_bytes())
    yield "edges", unit(b"", b"12then 4ms 12.3s 4..5 0x 0xFFx 12_ 0x1_z",
                        b'"escaped\\"quote" "unclosed\\\nnext\r\n"unfinished',
                        b"@a @1 @ A @`use` _ _x \x00\x80\x80\xf0\x9f\x8c\xb1",
                        b"f   -- trailing\r\n -- free\nuse\t\nreturn", b"a;b\nc")
    yield "bytes", unit(bytes(range(256)), *(bytes([b]) for b in range(256)))
    for directory in ("src", "lang/test", "tests/compiler"):
        yield directory, unit(*(p.read_bytes() for p in sorted(Path(directory).rglob("*.g"))))
    yield "last token", unit(b"+" * (TOKENS_MAX - 1))
    yield "last byte", unit(b"`use`", b" " * (SOURCE_MAX - 3))


def check(peer):
    for name, data in fixtures():
        control = subprocess.check_output([BUILD / "lex"], input=data)
        got = test.exchange(peer, data, len(control))
        assert len(got) == len(control), (name, len(got), len(control))
        if got != control:
            i = next(i for i, (a, b) in enumerate(zip(control, got)) if a != b)
            start = 0 if i < 4 else i - (i - 4) % 12
            raise AssertionError((name, start, control[start:start+12], got[start:start+12]))
        print(name, (len(got) - 4) // 12, "tokens")

    for data, error in ((b"123", "short file header"), (unit(b"a")[:-1], "short file"),
                        (unit(b"+" * TOKENS_MAX), f"more than {TOKENS_MAX} tokens"),
                        (unit(b" " * SOURCE_MAX, b"a"), f"larger than {SOURCE_MAX} bytes"),
                        (unit(b" " * SOURCE_MAX, b" " * (EDIT_MAX - SOURCE_MAX + 1)), "edit capacity")):
        assert subprocess.run([BUILD / "lex"], input=data, capture_output=True).returncode == 1
        test.exchange(peer, data, 0, error)
    print("truncated and over-limit units refused")


def main(action=check, *, batch=False):
    subprocess.run([*source.MAKE, "guest-input", BUILD / "export", BUILD / "lex"], check=True)
    checked = BUILD / "scan.in"
    native = BUILD / "scan.bin"
    subprocess.run([BUILD / "export", "--program", "src", "tests.compiler.scan.main", checked], check=True)
    target = (BUILD / "target.bin").read_bytes()
    sdk = (BUILD / "guest/sdk").read_bytes()
    page = (BUILD / "linker/runtime.bin").read_bytes()
    test.session(lambda peer: native.write_bytes(linker.link(peer, target, checked.read_bytes(), sdk, page)))
    for scanner in (Path("_build/tests/compiler/scan.g.bin"), native):
        print(scanner)
        test.session(action, parent=scanner, batch=batch)


if __name__ == "__main__":
    main()
