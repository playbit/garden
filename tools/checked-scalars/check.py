"""Independent expectations for the three readers. Never build or run an input."""
from pathlib import Path


def case(name):
    return (Path(__file__).with_name("cases") / (name + ".g")).read_bytes()


def check(read, compiler):
    # Plain Whole reports program layout on success. Check the values printed by
    # the instrumented Whole and both smaller readers against the same answers.
    def accept(source, *rows):
        status, report = compiler(source)
        assert status == 0, (source, report)
        expected = bytearray()
        for label, expr, value, form in rows:
            start = source.index(b"const " + label.split()[0].encode() + b" ")
            init = source.index(expr.encode(), source.index(b"=", start) + 1)
            end = init + len(expr.encode())
            expected.extend(f"{label} {value} {start} {end} {init} {end} {form}\n".encode())
        actual = read(source)
        assert actual == (0, expected), (source, actual, expected)

    def reject(source):
        # Compare the entire ordered diagnostic stream, including sites.
        expected = compiler(source)
        assert expected[0] != 0 and expected[1], (source, expected)
        actual = read(source)
        assert actual == expected, (source, actual, expected)

    def refuse(source, prefix):
        # Valid general G, outside the trial. No successful prefix may leak.
        status, report = compiler(source)
        assert status == 0, (source, report)
        status, error = read(source)
        assert status == 1 and error.startswith(prefix) and len(error.splitlines()) == 1, (source, status, error)

    clock = case("clock")
    offset = ("OFFSET_MINUTES int", "-8 * 60", -480, "computed")
    accept(clock, offset)
    accept(case("forward"), ("OFFSET_MINUTES int", "HOURS * 60", -480, "computed"),
           ("HOURS int", "-8", -8, "computed"))
    # Application policy, even after a merge, plays no part in checking.
    accept(case("range"), ("OFFSET_MINUTES int", "841", 841, "literal"))
    accept(case("type"), ("ACCENT int", "5", 5, "literal"))
    accept(case("color"), ("ACCENT u32", "0x1000000", 0x1000000, "literal"))

    def palette(source, window=0x1E1E1E, text=0xF0F0F0, accent=0x2F6FD0, reference=False):
        colors = dict(WINDOW=window, TEXT=text, ACCENT=accent, DESKTOP=0x101418,
                      TITLE=0xC8CDD2, SKY=0x26323C, HIGHLIGHT=0x00C8FF)
        rows = [(name + " u32", f"0x{value:06X}", value, "literal") for name, value in colors.items()]
        if reference:
            rows[-1] = ("HIGHLIGHT u32", "ACCENT", accent, "computed")
        accept(source, *rows)

    palette(case("appearance"))
    palette(case("anna"), text=0x777777)
    palette(case("ben"), window=0x777777)
    palette(case("merged"), window=0x777777, text=0x777777)
    reference = case("reference")
    palette(reference, reference=True)
    palette(reference.replace(b"0x2F6FD0", b"0xFF0000"), accent=0xFF0000, reference=True)
    for name in ("unused", "cycle", "overflow"):
        reject(case(name))
    palette(reference, reference=True)

    accept(b"")
    accept(b"-- const FAKE int = 1")
    accept("-- π\r\nconst A int = -- note\n  (2 + -- more\n 3) ; const B u32 = 4  -- end".encode(),
           ("A int", "(2 + -- more\n 3)", 5, "computed"), ("B u32", "4", 4, "literal"))
    accept(b"const LOW int = -9223372036854775808\nconst HIGH int = 9223372036854775807\n"
           b"const MAX u32 = 0xFFFFFFFF\nconst MIN u32 = 0\nconst ZERO int = -0",
           ("LOW int", "-9223372036854775808", -(1 << 63), "computed"),
           ("HIGH int", "9223372036854775807", (1 << 63) - 1, "literal"),
           ("MAX u32", "0xFFFFFFFF", (1 << 32) - 1, "literal"),
           ("MIN u32", "0", 0, "literal"), ("ZERO int", "-0", 0, "computed"))
    for kind, expr, result in (
        ("u32", "1 << 31", 1 << 31), ("u32", "0xFFFFFFFF >> 31", 1),
        ("u32", "2 << 31", 0), ("int", "(7)", 7), ("int", "-7 % 3", -1),
        ("int", "-7 / 3", -2), ("int", "- -5", 5),
    ):
        accept(f"const V {kind} = {expr}".encode(), ("V " + kind, expr, result, "computed"))
    accept(b"const step int = 2\nconst T int = 3step",
           ("step int", "2", 2, "literal"), ("T int", "3step", 6, "computed"))
    accept(b"const A int = @B\nconst B int = 3\n",
           ("A int", "@B", 3, "computed"), ("B int", "3", 3, "literal"))
    accept(b"const A (int) = 123\nconst B ((u32)) = 4",
           ("A int", "123", 123, "literal"), ("B u32", "4", 4, "literal"))

    for bad in (
        b"const OFFSET_MINUTES int = 1", b"const V int = MISSING", b"const V u32 = other.ACCENT",
        b"const V u32 = @other.ACCENT", b"const N int = -9223372036854775808\nconst V int = -N",
        b"const V int = V", b"const V u32 = -1", b"const V u32 = 0 - 1",
        b"const V u32 = 1 << 32", b"const V u32 = 1 >> 33", b"const V int = 1 << 2",
        b"const V int = 9223372036854775807 + 1", b"const V int = -9223372036854775809",
        b"const V int = -9223372036854775808 / -1", b"const V int = 0 % 0",
        b"const V u32 = OFFSET_MINUTES", b"const V int = 1 / 0\nconst W int = MISSING",
        b"const V int =", b"const V u32 = 0x", b"\x00",
    ):
        reject(clock + bad)

    reject(b"const MonoTime int = 1")
    reject(clock + b"const MonoTime u32 = 1")
    reject(b"const MonoTime int = MISSING")
    reject(b"const A int = MISSING\nconst MonoTime int = 0")
    reject(b"const A int = MISSING\nconst MonoTime int = 0\nconst C int = 3")
    reject(b"const M int = MonoTime\nconst MonoTime int = MISSING")
    reject(b"const M int = MonoTime\nconst MonoTime int = 0\nconst B int = MISSING")
    reject(b"const step int = 3\nconst C int = 2.5step")
    reject(b"const step int = 3\nconst C u32 = 2.5step")
    reject(b"const A int = 1; const A int = 1 / 0")
    reject(b"const A int = " + b"(" * 80 + b"1" + b")" * 80)
    reject(b"const A int = B + C\nconst D u32 = 1 / 0")
    reject(b"const ABC int = 0\nconst B int = 1 << -1")
    reject(b"const A int = " + b"9" * 1024)
    reject(b"const A int = true")
    reject(b"const A int = -9223372036854775808 - 1")
    accept(b"const A int = 1; -- comment\nconst B int = (A + 2) * 3 -- last",
           ("A int", "1", 1, "literal"), ("B int", "(A + 2) * 3", 9, "computed"))

    refuse(case("function"), b"E008 main:0 Unsupported")
    for name, decl in (
        ("g", "global g int = 1"), ("p", "persist p int"), ("T", "type T = int"),
        ("given", "global given prog0"),
        ("VALUE", "const VALUE i32 = 1"), ("FLAG", "const FLAG bool = true"),
        ("FONT", 'const FONT str = blob "AvmUQ4BE3LAWMBDcMzjSmEqddYZ4FzDPZM5tJh5DX7mm"'),
    ):
        refuse(clock + decl.encode(), f"E008 {name}:0 Unsupported".encode())

    large = clock.rjust(4096)
    accept(large, offset)
    refuse(large + b" ", b"E004 ?:0 Limit")
    many = b"".join(f"const V{i} int = {i}\n".encode() for i in range(64))
    accept(many, *((f"V{i} int", str(i), i, "literal") for i in range(64)))
    refuse(many + clock, b"E004 ?:0 Limit")
    accept(clock, offset)
