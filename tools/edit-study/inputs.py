"""Shared traces. Each file edit splices (ordinal, removed count, new spans)
in the previous version's coordinates. Concatenating spans gives exact bytes.
"""
from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[2]


def tiny(i, value, width):
    head = f"const D{i:05} int = {value} -- ".encode()
    return head.ljust(width - 1, b"x") + b"\n"


def definitions(path):
    # These formatted files put all declarations in column zero. Keep attached
    # comments with the definition, the free namespace header in its own span
    # and blank lines at the end of the preceding span.
    body = path.read_bytes()
    starts = [m.start() for m in re.finditer(
        rb"^(?:--[^\n]*\n)*(?:scrub fn|fn|global|const|type) ", body, re.M)]
    if starts[0]:
        starts.insert(0, 0)
    return [body[i:j] for i, j in zip(starts, starts[1:] + [len(body)])]


def math_edits(parts):
    def where(marker):
        i, = [i for i, part in enumerate(parts) if marker in part]
        return i

    a = where(b"fn nearest ")
    b = where(b"fn sincos ")
    rename = [where(b"const LN2_LOW "), where(b"fn exp ")]
    comments = [where(b"fn sqrt "), b]
    # Each pair restores the exact input. Move nearest before sincos and
    # back. Its removal shifts its position in the inverse by one.
    cycle = [
        [(a, 0, [b"const TWO int = 2\n\n"])],
        [(a, 1, [])],
        [(a, 1, []), (b, 0, [parts[a]])],
        [(a, 0, [parts[a]]), (b - 1, 1, [])],
        [(i, 1, [parts[i].replace(b"LN2_LOW", b"LOG2_LOW")]) for i in rename],
        [(i, 1, [parts[i]]) for i in rename],
        [(i, 1, [b"-- Example.\n" + parts[i]]) for i in comments],
        [(i, 1, [parts[i]]) for i in comments],
    ]
    return [{1: edits} for edits in cycle] * 8


def cases():
    for width in (32, 64, 96):
        for count in (16, 256, 4096):
            for name, stride in (("hot", 0), ("sparse", 97)):
                parts = [tiny(i, 10000 + i, width) for i in range(count)]
                steps = []
                for j in range(64):
                    i = stride * j % count
                    steps.append({1: [(i, 1, [tiny(i, 30000 + j, width)])]})
                yield f"{name}-{width}-{count}", {1: parts}, steps

    parts = [tiny(i, 10000 + i, 64) for i in range(4096)]
    yield "fragmented", {1: parts}, [
        {1: [(i, 1, [tiny(i, 30000 + i + j, 64)]) for i in range(0, 4096, 32)]}
        for j in range(64)]

    parts = definitions(ROOT / "src/std/math.g")
    yield "math", {1: parts}, math_edits(parts)

    svg = (ROOT / "host/macos/Garden.icon/Assets/garden.svg").read_bytes().splitlines(True)
    files = [p for p in sorted((ROOT / "src/std").rglob("*.g")) if p.stat().st_size <= 8192]
    tree = {i: definitions(p) for i, p in enumerate(files[:64], 1)}
    steps = [{i: [(len(parts) - 1, 1, [b"-- Example.\n" + parts[-1]])]}
             for i, parts in tree.items()]
    tree[65] = svg.copy()
    yield "tree", tree, steps

    # Give the span codec line boundaries in other text formats.
    lines = (ROOT / "README.md").read_bytes().splitlines(True)
    line, = [i for i, line in enumerate(lines) if b"clean-slate" in line]
    yield "prose", {1: lines}, [
        {1: [(line, 1, [lines[line].replace(b"clean-slate", word)])]}
        for word in (b"small", b"clean-slate") * 32]

    assert b'width="512"' in svg[0]
    yield "svg", {1: svg}, [
        {1: [(0, 1, [svg[0].replace(b'width="512"', b'width="%d"' % w)])]}
        for w in range(513, 577)]

    # The settings trial at 3ffc8651f and the bare minute count from #782.
    for label, prefix in (("clock", b"offset_minutes = "), ("minutes", b"")):
        yield label, {1: [prefix + b"0\n"]}, [
            {1: [(0, 1, [prefix + b"%d\n" % n])]}
            for n in (-480, -465, -720, 840, 330, 345, 60, 0) * 8]

    # Opaque binary records including NUL and invalid UTF-8. No common edges.
    blocks = [bytes(range(256)) for _ in range(16)]
    yield "binary", {1: blocks}, [
        {1: [(i, 1, [bytes(b ^ (j+1) for b in blocks[i])]) for i in range(16)]}
        for j in range(64)]
