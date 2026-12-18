"""N8.2. Compare each member, binding and source identity in a pinned Source pack."""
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
        (tree / "lib").mkdir()
        (tree / "probe.g").write_text("fn main = { use lib.data; let _ = sourceof data.value }\n")
        roots = []
        for comment in ("first", "second"):
            (tree / "lib/data.g").write_text(f"-- {comment}\nfn value = 1\n")
            frozen = freeze(tree, "probe.main")
            roots.append(frozen[0])
            yield comment, "probe.main", frozen
        assert roots[0] != roots[1]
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
    limit = 12 + 65535 * (100 + 12) + 4 * (1 << 19) + 40 * (2304 << 10)
    result = test.exchange(peer, b"\xff" * 4 + root + data, limit)
    entry, tokens, total = struct.unpack_from("<III", result)
    links = 12 + total * 100
    rows = list(struct.iter_unpack("<9I32s32s", result[12:links]))
    base = links + 4 * sum(row[7] for row in rows)
    targets = struct.iter_unpack("<I", result[links:base])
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
    for j, row in enumerate(rows):
        group, index, start, end, text, stop, edges, count, node, thash, source = row
        assert expected.pop((group, index)) == (start, end, text, stop, edges, count)
        assert thash == digest(objects[text])
        identity = digest(objects[group])
        if struct.unpack_from("<I", objects[group], 1)[0] > 1:
            identity = digest(b"\x05" + identity + struct.pack("<I", index))
        assert source == identity
        if j == entry:
            assert data[start:end].decode() == name and source == root
        for _ in range(count):
            target = rows[next(targets)[0]]
            stop_name = data.index(0, edges)
            assert data[edges:stop_name] == data[target[2]:target[3]]
            assert data[stop_name+1:stop_name+33] == (bytes(32) if group == target[0] else target[10])
            edges = stop_name + 33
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
        syntax.walk(tree, nodes, [(root, row[8])], seen, tok)
        pos = end
        tok += ntok
    assert pos == len(control) and tok == tokens
    print(name, len(objects), "objects", total, "definitions", tokens, "tokens", len(seen), "nodes")


def syntax_error(peer, root, data, namespace, source):
    control = subprocess.run([test.BUILD / "syntax", "--stored", namespace],
                             input=lex.unit(source), capture_output=True)
    assert control.returncode == 1 and not control.stdout
    first = control.stderr.partition(b"\n")[0]
    result = test.exchange(peer, b"\xff" * 4 + root + data, 0, first,
                           diagnostic_limit=len(source) + 1024)
    assert result == first, (result, first)


def namespace_limits(peer):
    for size in (4096, 4097, 4098, 1021, 1022):
        # The last case has one intermediate directory and 1022 leaves.
        names = [f"old.f{i:04}".encode() if size > 1022 else f"old.n{i:04}.f".encode()
                 for i in range(size)]
        group = bytearray(b"\x04" + struct.pack("<I", size))
        texts = []
        for i, name in enumerate(names):
            target = names[(i + 1) % size]
            text = b"\x01fn " + name.split(b".")[-1] + b" = @" + target + b" ()\n"
            texts.append(text)
            group += name + b"\0" + digest(text) + struct.pack("<I", 1) + target + bytes(33)
        selector = b"\x05" + digest(group) + bytes(4)
        data = lex.unit(selector, group, *texts)
        if size in (4096, 1021):
            compare(peer, digest(selector), data, names[0].decode())
        elif size > 4096:
            syntax_error(peer, digest(selector), data, "old", b"\n".join(t[1:] for t in texts))
        else:
            test.exchange(peer, b"\xff" * 4 + digest(selector) + data, 0, "more than 1024 namespaces")
    # The root is first on the wire. The other file is parsed first.
    a, z = b"\x01fn bad = {\n", b"\x01fn bad = 0x\n"
    child = b"\x04" + struct.pack("<I", 1) + b"a.bad\0" + digest(a) + bytes(4)
    root = (b"\x04" + struct.pack("<I", 1) + b"z.bad\0" + digest(z)
            + struct.pack("<I", 1) + b"a.bad\0" + digest(child))
    syntax_error(peer, digest(root), lex.unit(root, z, child, a), "a", a[1:])
    for namespace in ("old", "new"):
        for source in (b"fn bad = {\n", b"fn bad = \xff\n", b"fn bad = 0x" + b"g" * 5000 + b"\n"):
            text = b"\x01" + source
            group = b"\x04" + struct.pack("<I", 1) + namespace.encode() + b".bad\0" + digest(text) + bytes(4)
            syntax_error(peer, digest(group), lex.unit(group, text), namespace, source)


def bad_bindings(peer):
    def member(name, text, *edges):
        return (name + b"\0" + digest(text) + struct.pack("<I", len(edges))
                + b"".join(key + b"\0" + value for key, value in edges))

    def group(*members):
        return b"\x04" + struct.pack("<I", len(members)) + b"".join(members)

    def reject(reason, root, *objects):
        test.exchange(peer, b"\xff" * 4 + digest(root) + lex.unit(root, *objects), 0, reason)

    a, b = b"\x01fn a = 1\n", b"\x01fn b = 2\n"
    first, second = group(member(b"a", a)), group(member(b"b", b))
    text = b"\x01fn main = @a + @b\n"
    wrong = group(member(b"main", text, (b"a", digest(second)), (b"b", digest(first))))
    reject("wrong source revision", wrong, text, first, second, a, b)
    missing = group(member(b"main", text, (b"absent", digest(first))))
    reject("missing source declaration", missing, text, first, a)
    other = b"\x01-- comment\nfn a = 1\n"
    extra = group(member(b"a", other))
    duplicate = group(member(b"main", text, (b"a", digest(first)), (b"b", digest(extra))))
    reject("duplicate source declaration", duplicate, text, first, extra, a, other)
    for left, right in (([(b"b", bytes(32))], []), ([], [(b"a", bytes(32))])):
        pair = group(member(b"a", a, *left), member(b"b", b, *right))
        selector = b"\x05" + digest(pair) + bytes(4)
        reject("disconnected source group", selector, pair, a, b)


def check(peer, cases):
    bad_bindings(peer)
    namespace_limits(peer)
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
                          (b"fn use = use  \n", "noncanonical"),
                          (b"fn use = 0\nfn second = 0\n", "expected one"),
                          (b"-- empty\n", "expected one"),
                          (b"fn use = 1\n-- loose\n", "expected one")):
        text = b"\x01" + source
        group = b"\x04" + struct.pack("<I", 1) + b"old.use\0" + digest(text) + bytes(4)
        data = lex.unit(group, text)
        if error:
            test.exchange(peer, b"\xff" * 4 + digest(group) + data, 0, error)
        else:
            compare(peer, digest(group), data, "old.use")
    print("malformed source packs refused")


if __name__ == "__main__":
    subprocess.run(["gmake", test.BUILD / "snapshot", test.BUILD / "syntax"], check=True)
    cases = list(fixtures())
    lex.main(lambda peer: check(peer, cases))
