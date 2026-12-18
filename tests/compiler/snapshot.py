"""N8.1. Read a complete Source pack v2 payload with a pinned root."""
import hashlib
from pathlib import Path
import struct
import subprocess
import tempfile

import lex
import syntax
import test


def digest(data):
    return hashlib.sha256(data).digest()


def freeze(tree, name):
    data = subprocess.check_output([test.BUILD / "snapshot", tree, name])
    return data[:32], data[32:]


def fixtures():
    with tempfile.TemporaryDirectory() as tmp:
        tree = Path(tmp)
        (tree / "sys").mkdir()
        (tree / "probe.g").write_text("""fn main = {
  let _ = sourceof sys.runtime.memcmp
  let _ = sourceof sys.runtime.memcpy
  let _ = sourceof sys.runtime.memset
}
""")
        for key, text in (("stock", test.STOCK), ("edited", test.EDITED)):
            (tree / "sys/runtime.g").write_text(text)
            yield key, "probe.main", freeze(tree, "probe.main")
        (tree / "probe.g").write_text("""fn left = { let _ = sourceof right }
fn right = { let _ = sourceof left }
""")
        yield "cycle", "probe.right", freeze(tree, "probe.right")
        (tree / "prelude.g").write_bytes(Path("src/prelude.g").read_bytes())
        (tree / "probe.g").write_bytes(Path("tests/compiler/generic.g").read_bytes())
        yield "generic", "probe.main", freeze(tree, "probe.main")
    for name in ("tests.hello.main", "tests.compiler.rebuild.main", "sys.home.main"):
        yield name, name, freeze("src", name)


def records(data):
    pos = 0
    while pos < len(data):
        size, = struct.unpack_from("<I", data, pos)
        pos += 4
        yield pos, data[pos:pos + size]
        pos += size
    assert pos == len(data)


def compare(peer, root, data, name):
    limit = 12 + 65535 * 36 + 40 * (2304 << 10)
    result = test.exchange(peer, b"\xff" * 4 + root + data, limit)
    entry, tokens, total = struct.unpack_from("<III", result)
    base = 12 + total * 36
    rows = list(struct.iter_unpack("<9I", result[12:base]))
    spans = struct.iter_unpack("<3I", result[base:base + 12 * tokens])
    nodes = list(struct.iter_unpack("<7I", result[base + 12 * tokens:]))
    objects = dict(records(data))
    texts = []
    # Derive spans from the records independently of the reader's offsets.
    expected = {}
    positions = {digest(obj): pos for pos, obj in objects.items()}
    for group, obj in objects.items():
        if obj[0] != 4:
            continue
        members, = struct.unpack_from("<I", obj, 1)
        pos = group + 5
        for index in range(members):
            end = data.index(0, pos)
            text = positions[data[end + 1:end + 33]]
            count, = struct.unpack_from("<I", data, end + 33)
            edges = end + 37
            expected[group, index] = (pos, end, text, text + len(objects[text]), edges, count)
            pos = edges
            for _ in range(count):
                pos = data.index(0, pos) + 33
        assert pos == group + len(obj)
    for j, (group, index, start, end, text, stop, edges, count, node) in enumerate(rows):
        assert expected.pop((group, index)) == (start, end, text, stop, edges, count)
        if j == entry:
            assert data[start:end].decode() == name
            identity = digest(objects[group])
            if objects[4][0] == 5:
                identity = digest(b"\x05" + identity + struct.pack("<I", index))
            assert identity == root
        assert data[text] == 1
        texts.append(data[text + 1:stop])
    assert not expected and entry < len(rows)
    control = subprocess.check_output([test.BUILD / "syntax", "--stored"], input=lex.unit(*texts))
    pos = tok = 0
    seen = set()
    for row in rows:
        ntok, count = struct.unpack_from("<2I", control, pos)
        pos += 8
        for _ in range(ntok):
            offset, length, kind = struct.unpack_from("<IIB", control, pos)
            assert next(spans) == (row[4] + 1 + offset, length, kind)
            pos += 12
        root, tail = struct.unpack_from("<II", control, pos)
        pos += 8
        end = pos + 28 * count
        tree = list(struct.iter_unpack("<7I", control[pos:end]))
        assert root and not tail
        syntax.walk(tree, nodes, [(root, row[-1])], seen, tok)
        pos = end
        tok += ntok
    assert pos == len(control) and tok == tokens
    print(name, len(objects), "objects", total, "definitions", tokens, "tokens", len(seen), "nodes")


def check(peer, cases):
    for key, name, (root, data) in cases:
        compare(peer, root, data, name)
        if key == "cycle":
            sequence = [obj for _, obj in records(data)]
            compare(peer, root, lex.unit(sequence[0], *reversed(sequence[1:])), name)
            selector = sequence[0][:-4] + struct.pack("<I", 2)
            test.exchange(peer, b"\xff" * 4 + digest(selector) + lex.unit(selector, *sequence[1:]),
                          0, "bad source index")
    assert cases[0][2][0] != cases[1][2][0]
    root, data = cases[0][2]
    first = next(records(data))[1]
    for bad, reason in ((data[:2], "truncated"), (data[:-1], "length"),
                        (lex.unit(first), "missing source"), (data + lex.unit(first), "duplicate"),
                        (data + lex.unit(b"\x01extra\n"), "unreachable"),
                        (lex.unit(bytes(1048536)), "length"), (lex.unit(b""), "length")):
        test.exchange(peer, b"\xff" * 4 + root + bad, 0, reason)
    test.exchange(peer, b"\xff" * 4 + bytes(32) + data, 0, "wrong source root")
    for obj, reason in ((b"\x05" + bytes(35), "bad source selector"),
                        (b"\x04\x01\0\0\0x.\0" + bytes(36), "bad source member"),
                        (b"\x04\x01\0\0\0X.y\0" + bytes(36), "bad source member")):
        test.exchange(peer, b"\xff" * 4 + digest(obj) + lex.unit(obj), 0, reason)
    many = lex.unit(*(struct.pack("<I", i) for i in range(16385)))
    large = lex.unit(*(bytes([i]) * 1048535 for i in range(9)))
    for data, reason in ((many, "too many source objects"), (large, "source pack too large")):
        test.exchange(peer, b"\xff" * 4 + root + data, 0, reason)
    for source, error in ((b"fn use = use\n", None), (b"fn wrong = 0\n", "wrong stored"),
                          (b"fn use = 0x" + b"g" * 5000 + b"\n", "invalid stored syntax"),
                          (b"fn use = use  \n", "noncanonical"),
                          (b"fn use = {\n", "invalid stored syntax"),
                          (b"fn use = 0\nfn second = 0\n", "expected one"),
                          (b"-- empty\n", "expected one"),
                          (b"fn use = 1\n-- loose\n", "expected one")):
        text = b"\x01" + source
        group = b"\x04" + struct.pack("<I", 1) + b"old.use\0" + digest(text) + bytes(4)
        data = lex.unit(group, text)
        if error:
            if error == "invalid stored syntax":
                control = subprocess.run([test.BUILD / "syntax", "--stored"],
                                         input=lex.unit(source), capture_output=True)
                assert control.returncode == 1 and not control.stdout
                error = control.stderr.decode().splitlines()[0]
            test.exchange(peer, b"\xff" * 4 + digest(group) + data, 0, error,
                          diagnostic_limit=len(source) + 256)
        else:
            compare(peer, digest(group), data, "old.use")
    print("malformed source packs refused")


if __name__ == "__main__":
    subprocess.run(["gmake", test.BUILD / "snapshot", test.BUILD / "syntax"], check=True)
    cases = list(fixtures())
    lex.main(lambda peer: check(peer, cases))
