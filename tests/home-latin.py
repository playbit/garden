"""Exercise the real Home composer on a fresh incognito instance; save PNGs in argv[1]."""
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
RUN = re.compile(r"glyph-run at (-?\d+),(-?\d+) (\d+)x(\d+) visible \S+ \S+ color (\w+) (.*)$")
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
            x, y, w, h = map(int, m.groups()[:4])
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


def exercise(home, name, out):
    def cli(op, *args):
        return home.garden(name, op, *args).stdout

    def tree():
        return cli("tree")

    def key(code):
        cli("input", f"key {code} down", f"key {code} up")

    def caret(x):
        return wait(tree, lambda t: f"rect at {x},755 1x18" in t)

    def focus():
        cli("input", "move 1030 762", "down left", "up left", "move 800 600")

    def shot(stem):
        cli("shot", "-f", str(out / (stem + ".png")))

    font = out / "Garden.ttf"
    font.write_bytes(font_bytes())
    wait(tree, lambda t: "glyph-run at 1028,755" in t)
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
    assert "rect at 1099,755 6x18" in selected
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
            label = re.search(r'text at (\d+),(\d+) [^\n]*"' + re.escape(button) + '"$', tree(), re.M)
            assert label, button
            cli("input", f"move {int(label[1]) + 3} {int(label[2]) + 4}",
                "down left", "up left", "move 800 600")
        previous = weight
        ref = shape(font, SAMPLE.encode(), weight=weight)
        advance = sum(g["ax"] for g in ref)
        cx = 1028 + ((advance * 14 * 64 + 1024) // 2048 + 32) // 64
        shown = wait(tree, lambda t: f'"Weight {weight}"' in t and f"rect at {cx},755 1x18" in t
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
    label = re.search(r'text at (\d+),(\d+) [^\n]*"New thread"', tree())
    assert label
    cli("input", f"move {int(label[1]) + 3} {int(label[2]) + 5}", "down left", "up left")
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
