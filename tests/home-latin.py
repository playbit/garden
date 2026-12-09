"""Exercise the real Home composer on a fresh incognito instance; save PNGs in argv[1]."""
from itertools import groupby
from pathlib import Path
import re
import subprocess
import sys
import time
from uuid import uuid4

from edr import png
from text_shape import font_bytes, shape

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools/sharing"))
from home_clipboard import Clipboard

SAMPLE = "AV office -> x́"
PARAGRAPH = "A narrow paragraph: office -> x́ with several words and visible ink."
RUN = re.compile(r"glyph-run at (-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?) ([\d.]+)x([\d.]+) visible \S+ \S+ color (\w+) (.*)$")
BLACK = "3c00000000000000"
WHITE = "3c003c003c003c00"


class Home(Clipboard):
    # A pointer, modifier and character each take effect on a different frame.
    def garden(self, instance, op, *args):
        if op == "input" and len(args) > 1:
            for event in args:
                result = super().garden(instance, op, event)
                time.sleep(.06)
            return result
        return super().garden(instance, op, *args)


def wait(read, accept):
    deadline = time.monotonic() + 12
    while time.monotonic() < deadline:
        try:
            result = read()
            if accept(result):
                return result
        except subprocess.CalledProcessError as error:
            result = error.stderr
        time.sleep(.08)
    raise AssertionError(result)


def runs(tree):
    for line in tree.splitlines():
        m = RUN.search(line)
        if m:
            x, y, w, h = (round(float(v)) for v in m.groups()[:4])
            glyphs = [tuple(map(int, re.split(r"[@,]", s))) for s in m[6].split()]
            yield x, y, w, h, m[5], glyphs


def verify_row(font, text, nodes, weight=400):
    ref = shape(font, text.encode(), weight=weight)
    origins = [(gid, (x - nodes[0][0]) * 64 + dx, dy) for x, y, w, h, ink, gs in nodes
               for gid, dx, dy in gs]
    pen = 0
    expected = []
    for g in ref:
        expected.append((g["g"], ((pen + g["dx"]) * 14 * 64 + 1024) // 2048,
                         14 * 64 - (g["dy"] * 14 * 64 + 1024) // 2048))
        pen += g["ax"]
    assert origins == expected, (text, origins, expected)


# Each tuple is a whole editing grapheme, with its requested presentation.
MIXED = [("A", False), ("©︎", False), (" ", False), ("©️", True), (" ", False),
         ("👍🏽", True), (" ", False), ("👩‍💻", True), (" ", False), ("1️⃣", True),
         (" ", False), ("🇸🇪", True), (" ", False), ("🇪🇨", True), ("Z", False)]


def mixed_field(home, name, out, font, cli, key, caret, focus, tree, shot):
    noto = ROOT / "src/sys/noto-emoji.ttf"
    text = "".join(s for s, _ in MIXED)
    def reference(graphemes):
        offset = pen = 0
        expected = []
        for color, group in groupby(graphemes, key=lambda item: item[1]):
            span = "".join(cluster for cluster, _ in group).encode()
            for glyph in shape(noto if color else font, span):
                expected.append((int(color), glyph["g"], offset + glyph["cl"], pen, glyph["ax"]))
                pen += glyph["ax"]
            offset += len(span)
        return expected, pen

    origin = lambda units: (units * 14 * 64 + 1024) // 2048
    expected, pen = reference(MIXED)
    stops = [1028]
    offset = 0
    for cluster, _ in MIXED:
        offset += len(cluster.encode())
        at = next((p for _, _, cl, p, _ in expected if cl >= offset), pen)
        stops.append(1028 + (origin(at) + 32) // 64)

    loaded = cli("load", "-w", "10", "_build/tests/emoji.g.bin")
    assert "exited with 0" in loaded, loaded
    transcript = cli("console", "-l", "100")
    got = [tuple(map(int, m.groups())) for m in
           re.finditer(r"mixed glyph (\d+) (\d+) (\d+) (\d+) (\d+)", transcript)]
    assert got == expected, (got, expected)

    focus()
    home.paste(name, text)
    nodes = [n for n in runs(caret(stops[-1])) if n[1] == 755]
    origins = [(gid, (x - 1028) * 64 + dx, dy) for x, y, w, h, ink, gs in nodes for gid, dx, dy in gs]
    assert origins == [(g, origin(p), 896) for color, g, cl, p, advance in expected]
    shot("mixed-emoji")
    px = png(out / "mixed-emoji.png")
    def colors(cluster):
        i = next(i for i, item in enumerate(MIXED) if item[0] == cluster)
        return [px(x, y) for x in range(stops[i], stops[i + 1]) for y in range(756, 772)]
    def blue(c):
        return c[2] > c[0] + 50 and c[2] > c[1] + 25
    def yellow(c):
        return c[0] > c[2] + 90 and c[1] > c[2] + 65
    for flag in ("🇸🇪", "🇪🇨"):
        samples = colors(flag)
        assert sum(map(blue, samples)) >= 8 and sum(map(yellow, samples)) >= 8, flag
    assert any(r > g + 70 and r > b + 40 for r, g, b in colors("🇪🇨"))
    assert any(max(c) < 48 for c in colors("Z"))

    for x in reversed(stops[:-1]):
        key(105)
        caret(x)
    for x in stops[1:]:
        key(106)
        caret(x)
    for count in reversed(range(len(MIXED))):
        key(14)
        # Removing the last grapheme can change its neighbour's kerning.
        _, end = reference(MIXED[:count])
        caret(1028 + (origin(end) + 32) // 64)

    home.paste(name, "A🇸🇪🇪🇨Z")
    key(102)
    key(106)
    for remaining in (["🇪🇨", "Z"], ["Z"]):
        key(111)
        wanted = [shape(font, b"A")[0]["g"]] + [
            shape(font if c == "Z" else noto, c.encode())[0]["g"] for c in remaining]
        wait(tree, lambda t: [g for n in runs(t) if n[1] == 755 for g, dx, dy in n[-1]] == wanted)
    key(107)
    key(14)
    key(14)
    caret(1028)
    print("Home mixed Inter and Noto: reference clusters and advances, both flags, trailing Z, "
          "left/right traversal, backspace and forward delete")


def exercise(home, name, out):
    def cli(op, *args):
        return home.garden(name, op, *args).stdout

    def tree():
        return cli("tree")

    def key(code):
        cli("input", f"key {code} down", f"key {code} up")

    def caret(x):
        return wait(tree, lambda t: f"box at {x},755 1x18" in t)

    def focus():
        cli("input", "move 1030 762", "down left", "up left", "move 800 600")

    def shot(stem):
        cli("shot", "-f", str(out / (stem + ".png")))

    font = out / "Garden.ttf"
    font.write_bytes(font_bytes())
    wait(tree, lambda t: "glyph-run at 1028,755" in t)
    mixed_field(home, name, out, font, cli, key, caret, focus, tree, shot)
    focus()
    home.paste(name, SAMPLE)
    typed = caret(1117)
    verify_row(font, SAMPLE, [n for n in runs(typed) if n[1] == 755])
    shot("after")
    after = png(out / "after.png")
    assert after(1116, 755) == after(1118, 755) != after(1117, 755)
    for x in (1109, 1105, 1099):
        key(105)
        caret(x)
    cli("input", "key 42 down")
    key(106)
    selected = caret(1105)
    assert "box at 1099,755 6x18" in selected
    shot("selected")
    pixel = png(out / "selected.png")
    highlight = pixel(1099, 755)
    assert all(pixel(x, 755) == highlight for x in range(1099, 1105))
    assert pixel(1098, 755) == pixel(1106, 755)
    assert len({highlight, pixel(1098, 755), pixel(1105, 755)}) == 3
    cli("input", "key 42 up")
    key(106)  # collapse the selection
    for x in (1109, 1117):
        key(106)
        caret(x)
    key(14)
    deleted = caret(1109)
    verify_row(font, SAMPLE[:-2], [n for n in runs(deleted) if n[1] == 755])
    key(28)
    wait(lambda: cli("thread", "read", "2"), lambda t: "Person: AV office -> \n" in t)
    focus()
    home.paste(name, SAMPLE)
    caret(1117)
    key(28)
    wait(lambda: cli("thread", "read", "2"), lambda t: "Person: " + SAMPLE + "\n" in t)
    print("Home: caret 1117 → 1109 → 1105 → 1099; selection [1099,1105); one backspace removed 78 cc 81")

    # Vary a focused field and a wrapped message together. Compare each
    # presented step with the independent host shape at the displayed weight.
    focus()
    home.paste(name, SAMPLE)
    cli("thread", "say", "2", "W" * 30)
    coverage = {}
    breaks = {}
    for weight in [400, *range(500, 901, 100), *range(800, 99, -100), 200, 300, 400]:
        if coverage:
            button = "+" if weight > previous else "-"
            label = re.search(r'text at (-?[\d.]+),(-?[\d.]+) [^\n]*"' + re.escape(button) + '"$', tree(), re.M)
            assert label, button
            cli("input", f"move {round(float(label[1])) + 3} {round(float(label[2])) + 4}",
                "down left", "up left", "move 800 600")
        previous = weight
        ref = shape(font, SAMPLE.encode(), weight=weight)
        advance = sum(g["ax"] for g in ref)
        cx = 1028 + ((advance * 14 * 64 + 1024) // 2048 + 32) // 64
        shown = wait(tree, lambda t: f'"Weight {weight}"' in t and f"box at {cx},755 1x18" in t
                     and any(n[4] == WHITE for n in runs(t)))
        verify_row(font, SAMPLE, [n for n in runs(shown) if n[1] == 755], weight)
        ws = shape(font, b"W" * 30, weight=weight)
        rows = {}
        for n in runs(shown):
            if n[4] == WHITE and all(g[0] == ws[0]["g"] for g in n[-1]):
                rows.setdefault(n[1], []).append(n)
        expected = []
        width = count = 0
        for g in ws:
            if (width + g["ax"]) * 14 > 196 * 2048:
                expected.append(count)
                width = count = 0
            width += g["ax"]
            count += 1
        expected.append(count)
        assert [sum(len(n[-1]) for n in row) for row in rows.values()] == expected
        breaks[weight] = expected
        for count, row in zip(expected, rows.values()):
            verify_row(font, "W" * count, row, weight)
        shot(f"weight-{weight}")
        px = png(out / f"weight-{weight}.png")
        assert px(cx, 755) == (0, 0, 0)
        coverage[weight] = sum(167 - px(x, y)[0] for x in range(1028, cx) for y in range(755, 773))
    assert coverage[100] < coverage[400] < coverage[900]
    assert breaks[100] != breaks[900]
    print("Home weight 100/400/900 ink and row lengths:",
          [(w, coverage[w], breaks[w]) for w in (100, 400, 900)])
    key(102)
    cli("input", "key 42 down")
    key(107)
    cli("input", "key 42 up")
    key(14)
    caret(1028)

    focus()
    split = "i" * 20 + "x́->"
    home.paste(name, split)
    split_tree = wait(tree, lambda t: len([n for n in runs(t) if n[1] == 755]) == 2)
    packets = [n for n in runs(split_tree) if n[1] == 755]
    assert [len(n[-1]) for n in packets] == [21, 2]
    verify_row(font, split, packets)
    print("Home: the 21 + 2 placements match one unsplit HarfBuzz run")

    cli("thread", "say", "2", PARAGRAPH)
    for stem, code, lines in [
        ("wide", 12, ["A narrow paragraph: office -> x́", "with several words and visible ink."]),
        ("narrow", 13, ["A narrow paragraph: office ->", "x́ with several words and", "visible ink."]),
    ]:
        cli("input", "key 125 down", f"key {code} down", f"key {code} up", "key 125 up")
        width = 2560 if stem == "wide" else 1280
        shown = wait(tree, lambda t: f": {width}x" in t and any(n[4] == WHITE for n in runs(t)))
        rows = {}
        for n in runs(shown):
            if n[4] == WHITE:
                rows.setdefault(n[1], []).append(n)
        ys = sorted(rows)[-len(lines):]
        assert all(b == a + 18 for a, b in zip(ys, ys[1:]))
        shot(stem)
        pixel = png(out / (stem + ".png"))
        for y, line in zip(ys, lines):
            row = rows[y]
            verify_row(font, line, row)
            x = row[0][0]
            end = max(n[0] + n[2] for n in row)
            ink = [(a, b) for a in range(x - 4, min(x + 235, width)) for b in range(y, y + 18)
                   if min(pixel(a, b)) > 130]
            assert ink and all(x <= a < end for a, b in ink)
            print(f"{stem} {line!r}: bounds [{x},{end}) at y={y}, ink {min(ink)[0]}..{max(ink)[0]}")

    # Thirteen W glyphs leave room for x alone in this 196-unit bubble.
    # Its non-joiner and fallback combining mark must move with x.
    prefix = "W" * 13
    grapheme = "x\u200c\u20d7"
    cli("thread", "say", "2", prefix + grapheme)
    ids = [g["g"] for g in shape(font, grapheme.encode())]

    def marked_row(t):
        return next((n for n in runs(t) if n[4] == WHITE and [g[0] for g in n[-1]] == ids), None)

    shown = wait(tree, marked_row)
    marked = marked_row(shown)
    verify_row(font, grapheme, [marked])
    verify_row(font, prefix, [n for n in runs(shown) if n[1] == marked[1] - 18 and n[4] == WHITE])
    print("Home: x, non-joiner and combining arrow moved to the next row together")

    # Start a new thread with a full composer. Its 32-byte title boundary
    # falls between the two bytes of é. Verify both objects through the gateway.
    label = re.search(r'text at (-?[\d.]+),(-?[\d.]+) [^\n]*"New thread"', tree())
    assert label
    cli("input", f"move {round(float(label[1])) + 3} {round(float(label[2])) + 5}", "down left", "up left")
    focus()
    key(102)
    cli("input", "key 42 down")
    key(107)
    cli("input", "key 42 up")
    title = "1" * 31
    full = title + "é" + "W" * 223
    assert len(full.encode()) == 256
    home.paste(name, full)
    wait(tree, lambda t: any(len(gs) > 10 and len({g[0] for g in gs}) == 1
                             for x, y, w, h, ink, gs in runs(t) if y == 755))
    key(28)
    wait(lambda: cli("thread", "read", "3"), lambda t: "Person: " + full + "\n" in t)
    assert re.search(r"^thread 3: [^\n]+: " + title + "$", cli("thread", "list"), re.MULTILINE)
    print("Home: 256-byte paste stored intact; derived title ends at byte 31")

    # Thread history shares the kit's element budget with the composer.
    for _ in range(2):
        cli("thread", "say", "3", "\n" * 2100)
    wait(tree, lambda t: "earlier messages are not shown" in t and "glyph-run at 1028,755" in t)
    focus()
    home.paste(name, "composer still here")
    key(28)
    wait(lambda: cli("thread", "read", "3"), lambda t: "Person: composer still here\n" in t)
    print("Home: composer submitted after two 2,100-line-feed messages")

    # A line can need a new scene packet at every face change. Retain the
    # newest bubbles that fit as a whole, including the visible tail.
    for ending in ("ONE", "TWO", "END"):
        cli("thread", "say", "3", "A⌚" * 900 + ending)
    end = [g["g"] for g in shape(font, b"END")]
    def latest_visible(t):
        visible = [gid for x, y, w, h, ink, glyphs in runs(t) if 0 <= y < 700
                   for gid, dx, dy in glyphs]
        return ("earlier messages are not shown" in t and "glyph-run at 1028,755" in t and
                any(visible[i:i + len(end)] == end for i in range(len(visible))))
    wait(tree, latest_visible)
    assert "nodes of the description are not shown" not in cli("console", "-l", "180")
    print("Home: densest alternating faces retain the newest visible message and composer")
    cli("thread", "note", "3", "x\n" * 1300 + "LAST")
    def last_note(t):
        return re.search(r'text at \d+,\d+ visible \d+,\d+ [1-9]\d*x[1-9]\d* color \w+ "LAST"$', t, re.M)
    wait(tree, last_note)
    assert "nodes of the description are not shown" not in cli("console", "-l", "180")
    print("Home: long fixed-cell note after mixed bubbles retains its visible last line")

    # At this width a note holds 35 Departure cells. A full row followed by
    # LF keeps its last word even when there is an earlier space.
    row = "x" * 16 + " " + "y" * 18
    cli("thread", "note", "3", (row + "\n") * 70 + "EDGE")
    wait(tree, lambda t: f'"{row}"' in t and
         re.search(r'text at \d+,\d+ visible \d+,\d+ [1-9]\d*x[1-9]\d* color \w+ "EDGE"$', t, re.M))
    assert "nodes of the description are not shown" not in cli("console", "-l", "180")

    # Three long ASCII notes plus five notes of multibyte fixed cells fit
    # together. Admit each whole note and the composer within the scene budget.
    for i in range(8):
        body = "a\n" * 1000 if i < 3 else ("😀" * 9 + "\n") * 103
        cli("thread", "note", "3", body + f"MARK{i}")
    shown = wait(tree, lambda t: '"MARK7"' in t)
    assert all(f'"MARK{i}"' in shown for i in range(8))
    assert "glyph-run at 1028,755" in shown
    assert "nodes of the description are not shown" not in cli("console", "-l", "180")
    print("Home: all eight fixed-cell notes and the composer fit without drops")


if __name__ == "__main__":
    out = Path(sys.argv[1]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    name = "latin-" + uuid4().hex[:8]
    home = Home(ROOT / "_build", False)
    apps = ["home.g", "gateway", "source", "gpu", "clipboard.g"]
    try:
        subprocess.run([home.cli, "boot", "-n", name, "offscreen=1", "incognito=1", "service=0", "home=0",
                        "gateway=1", "source=2", "gpu=3", "clipboard=4",
                        *[f"_build/apps/{app}.bin" for app in apps]], cwd=ROOT, check=True)
        try:
            exercise(home, name, out)
        finally:
            subprocess.run([home.cli, "halt", "-n", name], cwd=ROOT)
    finally:
        home.close()
