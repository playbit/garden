"""N8.1. Compare syntax before either compiler resolves names."""
from pathlib import Path
import struct
import subprocess

import lex
import test


def rendered(data):
    size, = struct.unpack_from("<I", data)
    return data[4:4 + size], data[4 + size:]


def compare(control, result):
    want, control = rendered(control)
    got, result = rendered(result)
    if want != got:
        pos = next((i for i, (x, y) in enumerate(zip(want, got)) if x != y), min(len(want), len(got)))
        raise AssertionError((pos, want[max(0, pos - 30):pos + 60], got[max(0, pos - 30):pos + 60]))
    # Allocation order differs. Visit the same child and sibling links.
    a = list(struct.iter_unpack("<7I", control[8:]))
    b = list(struct.iter_unpack("<7I", result[8:]))
    work = list(zip(struct.unpack_from("<II", control), struct.unpack_from("<II", result)))
    return walk(a, b, work, set(), 0)


def walk(a, b, work, seen, base):
    while work:
        i, j = work.pop()
        if not i and not j:
            continue
        assert i and j and j not in seen and (a[i][0], a[i][1] + base) == b[j][:2], (i, j, a[i], b[j])
        seen.add(j)
        # A storage namespace or field root is a token. An implicit
        # enum tag is the ordinal. Everything else here is a node.
        kind = a[i][0] & 255
        for column in range(2, 7):
            if (column == 3 and kind in (5, 11)) or (column == 5 and kind == 10):
                expected = a[i][column]
                if column == 3 and expected:
                    expected += base
                assert expected == b[j][column], (a[i], b[j])
            else:
                work.append((a[i][column], b[j][column]))
    return len(seen)


def corpus(peer):
    for root in ("lang/test", "src", "tests/compiler"):
        ok = errors = nodes = 0
        for path in sorted(Path(root).rglob("*.g")):
            if path.name.endswith(".binary.g"):
                continue  # Blob IDs for C programs
            control = subprocess.run([test.BUILD / "syntax", path], capture_output=True)
            payload = struct.pack("<I", 0xfffffffe) + path.read_bytes()
            try:
                if control.returncode:
                    assert control.returncode == 1 and not control.stdout
                    expected = control.stderr
                    assert test.exchange(peer, payload, 0, expected, diagnostic_limit=len(expected)) == expected
                    errors += 1
                else:
                    limit = 12 + 28 * lex.TOKENS_MAX + lex.EDIT_MAX
                    result = test.exchange(peer, payload, limit)
                    nodes += compare(control.stdout, result)
                    canonical, _ = rendered(result)
                    if payload[4:] != canonical:
                        again = test.exchange(peer, payload[:4] + canonical, limit)
                        assert rendered(again)[0] == canonical, path
                    ok += 1
            except AssertionError as e:
                raise AssertionError(path) from e
        print(root, ok, "trees", nodes, "nodes", errors, "diagnostics")


def boundaries(peer):
    # A stable second rendering alone misses changes such as two
    # results becoming a single await. Compare the reparsed tree to
    # the original C parse before consulting either formatter.
    for expr in ("T { a = (await x), b = y }", "(await a), b", "1 + (await a), b",
                 "!" * 63 + "spawn cell await a in ns, b", "!" * 63 + "spawn prog await a in ns, b",
                 "spawn cell await (spawn cell a) in ns, b", "spawn cell await (try a) in ns, b",
                 "spawn cell spawn coro (try a) in ns",
                 "await (await a), b", "select { send X ({ 1 }) ok => 2 }",
                 "select { send ns.X ({ x = 1, }) ok => 2 }", "1ms .value",
                 "1.5@lib.ms .value", "!" * 63 + "1ms .value",
                 "({ x = 1, })", "({ x = 1, y = 2 }).x + 1, b", "g { x = (if c then a else b), }",
                 'g { x = "' + "s" * 100 + '", }', "loop { x = 1, }"):
        source = ("fn f = " + expr + "\n").encode()
        if expr == "1ms .value":
            old = struct.pack("<I", 0xfffffffe) + b"fn f = (1ms).value\n"
            assert rendered(test.exchange(peer, old, 1 << 20))[0] == source
        path = test.BUILD / "input.g"
        path.write_bytes(source)
        _, original = rendered(subprocess.check_output([test.BUILD / "syntax", path]))
        tag = struct.pack("<I", 0xfffffffe)
        canonical, _ = rendered(test.exchange(peer, tag + source, 1 << 20))
        again, tree = rendered(test.exchange(peer, tag + canonical, 1 << 20))
        assert source == canonical == again, (source, canonical, again)
        a = list(struct.iter_unpack("<7I", original[8:]))
        b = list(struct.iter_unpack("<7I", tree[8:]))
        walk(a, b, list(zip(struct.unpack_from("<II", original), struct.unpack_from("<II", tree))), set(), 0)
        if expr.startswith("spawn cell await ("):
            # Moving the opening paren changes the token index of
            # await. Compare every child, suffix and sibling edge.
            old = source.replace(b"await (", b"(await ")
            path.write_bytes(old)
            _, before = rendered(subprocess.check_output([test.BUILD / "syntax", path]))
            assert rendered(test.exchange(peer, tag + old, 1 << 20))[0] == source
            a = list(struct.iter_unpack("<7I", before[8:]))
            shapes = [[(kind, 0, *links) for kind, _, *links in nodes] for nodes in (a, b)]
            roots = list(zip(struct.unpack_from("<II", before), struct.unpack_from("<II", tree)))
            walk(*shapes, roots, set(), 0)


def check(peer):
    boundaries(peer)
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
                       ("function types", "fn call f (fn @ns.A, (fn) -> int, str), g (fn -> byte)"),
                       ("nested", "type X = arr @sys.LIMIT (a.b.Pair (view byte) (arr 2 B))"),
                       ("modifiers", "raw fn f\nscrub fn g = 0\npersist root T in user"),
                       ("attributes", 'global buf arr 4 byte align 16 section "data"'),
                       ("fields", "type T = rec a int deprecated, b view byte in a"),
                       ("tags", "type X = enum#u64 A#0 | B#18446744073709551615 | C#0xff"),
                       ("blob", 'const B str = blob "' + "1" * 32 + '"'),
                       ("blob bytes", 'const B str = blob "' + "1" * 31 + '2"'),
                       ("qualified", "fn f = @lib.sub.Pair { 1, lib.N }"),
                       ("flat", 'fn f = { "' + 'x' * 87 + '" }'),
                       ("wrapped", 'fn f = { "' + 'x' * 88 + '" }'),
                       ("quoted", "fn f = { `use` " + "x" * 85 + " }"),
                       ("point", "type X = point " + "view " * 63 + "int"),
                       ("prefixes", "fn f = " + "try " * 1021 + "x"),
                       ("nested await", "fn f = await a, try await b, copy c"),
                       ("last definition", "fn f = x\n" * 4096)):
        path.write_text(text)
        control = subprocess.check_output([test.BUILD / "syntax", path])
        result = test.exchange(peer, struct.pack("<I", 0xfffffffe) + text.encode(), 1 << 20)
        print(name, compare(control, result), "syntax nodes")

    # Each leading comment adds one node. Fill the rest with spawns
    # so the suffix reaches the same boundary as the unit limit grows.
    def near_limit(head, part, nodes, remaining):
        count, comments = divmod(lex.TOKENS_MAX - remaining, nodes)
        return "-- a\n" * comments + head + part * count

    await_args = near_limit("fn f = await ", "spawn prog x,", 5, 11)
    deep = near_limit("fn f = ", "spawn prog x,", 5, 66)
    failures = [
        "type X = point " + "view " * 64 + "int",
        "fn f = " + "{ " * 31 + "x;" * (lex.EDIT_MAX // 62 + 1) + " }" * 31,
        "fn f = 0x" + "g" * 5000,
        b"fn f = \xff", "fn f = \u2028",
        "fn f x " + "a" * 5000 + " = 0",
        test.EDITED.replace("src[i]", "src[i"),
        "fn f = " + "T { " * 64 + "0" + " }" * 64,
        "fn f x " + "view " * 63 + "Pair int = 0", "type Pair AA B = rec x AA, y B",
        "fn f x arr 4byte = 0", "fn f = for i in x {}.x", "fn f = loop {}[1]",
        "fn f = x[a..b..c]", "fn main = { for i in 0..x..y { } }",
        "fn f = a == b..c..d", "fn f = if test Pair { x; fn h = 3 } then y",
        'const B str = blob "' + "1" * 33 + '"',
        'const B str = blob "' + "z" * 44 + '"',
        "type X = enum#byte A#256", "type X = enum#u64 A#18446744073709551616",
        "type X = enum#u16 A#0x10000", "type X = enum#i32 A#1", "type X = enum#byte A",
        "type X = " + "view " * 63 + "(fn -> )",
        "type X = Pair opt int", "type X = @int", "type X = (fn int -> )",
        "type X = rec value int in Y", "type X = arr lib.N @lib.", "scrub fn f",
        "global g int align x", "persist g byte in A", "const B str = blob \"abc\"",
        "fn f = match x { _ => a; A => b }", "fn f = select { recv ch => 1 }",
        "fn f = { use a.b.c.d.e.f.g.h.i; 0 }", "fn f = 0x10@ms", "fn f = go x",
        # Exhaust the node budget just before an invalid token, then
        # just after it. The first error must win in either order.
        near_limit("fn f = ", "spawn prog T{a=0},spawn prog x,", 14, 2) + "?",
        await_args + "try " * 8 + "if let x ? then 1",
        await_args + "try " * 6 + "select { ? }",
        await_args + "try " * 7 + "select { ? }",
        near_limit("fn f = {", "spawn prog x;", 5, 16) + "a;" * 4 + "use a.b.c.d.e.f.g.h.i}",
        deep + "!" * 63 + "{}",
        deep + "!" * 64 + "x",
        deep + "!" * 63 + "(-- a\nx)",
        near_limit("fn f = ", "spawn prog x,", 5, 67) + "!" * 63 + "x[0]",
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
        expected = control.stderr
        result = test.exchange(peer, struct.pack("<I", 0xfffffffe) + data, 0, expected,
                               diagnostic_limit=len(expected))
        assert result == expected, (result, expected)
    print(len(failures), "complete diagnostics and sites matched")
    corpus(peer)


if __name__ == "__main__":
    subprocess.run(["gmake", test.BUILD / "syntax"], check=True)
    lex.main(check)
