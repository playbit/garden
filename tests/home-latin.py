"""Exercise the real Home composer on a fresh incognito instance; save PNGs in argv[1].

Home's text is Inter at 13.75 units. A message is shaped in the program and
sent as glyph runs (docs/home.md 5): `garden tree glyphs` prints a run's
placements in 26.6 from its origin and the text its row's first run says,
and a case compares the placements with an independent HarfBuzz shape of
the same text at the weight shown. The composer is a field (cell/scene.h,
"Fields"), whose text the compositor holds, shapes and draws: the tree says
the text and its caret or selection in bytes, and where the caret and a
selection are drawn is read from a picture and compared with the same shape.
"""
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
# A field's line of the tree: its box, ink, scroll, the text between quotes or the first of it,
# its length, and its caret or its selection from the anchor to the caret, in bytes.
FIELD = re.compile(r"field at (-?[\d.]+),(-?[\d.]+) ([\d.]+)x([\d.]+) visible \S+ \S+ color (\w+)"
                   r"(?: scroll (-?[\d.]+),(-?[\d.]+))? (\".*\")(?: and (\d+) more)? (\d+) bytes?"
                   r" (?:caret (\d+)|selection (\d+)\.\.(\d+)) \[([a-z ]*)\]$")
RUN = re.compile(r"glyph-run at (-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?) ([\d.]+)x([\d.]+) visible \S+ \S+ color (\w+) (.*)$")
PLACED = re.compile(r"(\d+)@(-?\d+),(-?\d+)")
WHITE = "3c003c003c003c00"
# std.ui.latin: a line 16 units high, its baseline 13 under its top, text Medium.
LINE, BASE, MEDIUM = 16, 13, 500
# The composer's field: its text starts at x 1028 on the line whose top is
# at y 755, in a field 240 wide with 8 on each side (sys.home.panel).
FIELDX, FIELDY = 1028, 755
HINT = re.compile(r'glyph-run at \S+ \S+ visible [^\n]*"Let\'s make something"$', re.M)
# The console lines that say the kit left something out (std.ui).
DROPS = ("nodes of the description are not shown", "elements in a description: the last",
         "bytes of text in a description: the rest is cut")


class Home(Clipboard):
    # A pointer, modifier and character each take effect on a different frame.
    def garden(self, instance, op, *args):
        if op == "input" and len(args) > 1:
            for event in args:
                result = super().garden(instance, op, event)
                time.sleep(.06)
            return result
        return super().garden(instance, op, *args)


def wait(read, accept, seconds=40):
    deadline = time.monotonic() + seconds
    result = None
    while time.monotonic() < deadline:
        try:
            result = read()
            if accept(result):
                return result
        except subprocess.CalledProcessError as error:
            result = error.stderr
        time.sleep(.15)
    raise AssertionError(result if result is None or len(result) < 6000 else result[-6000:])


def fixed(v):
    """Font units (2048 an em) at 13.75 units in 26.6, as std.ui.latin.fixed: toward zero."""
    n = v * 880 + (1024 if v >= 0 else -1024)
    return n // 2048 if n >= 0 else -(-n // 2048)


def pixel(v):
    return (fixed(v) + 32) // 64


class Run:
    def __init__(self, m):
        self.x, self.y, self.w, self.h = (round(float(v)) for v in m.groups()[:4])
        self.ink = m[5]
        tail = m[6]
        self.glyphs = []
        at = 0
        while True:
            p = PLACED.match(tail, at)
            if p is None:
                break
            gid, dx, dy = map(int, p.groups())
            # The glyph's origin on the screen, in 26.6.
            self.glyphs.append((gid, self.x * 64 + dx, self.y * 64 + dy))
            at = p.end()
            while at < len(tail) and tail[at] == " ":
                at += 1
        rest = tail[at:]
        self.said = rest[1:-1] if rest.startswith('"') and rest.endswith('"') else None
        self.ids = [g[0] for g in self.glyphs]
        # The baseline of the run's row, in whole units.
        self.base = (self.glyphs[0][2] + 32) // 64 if self.glyphs else None


def runs(tree):
    for line in tree.splitlines():
        m = RUN.search(line)
        if m:
            yield Run(m)


def rows(tree, ink=None):
    """The runs of the tree by the baseline of their row, in its order."""
    found = {}
    for n in runs(tree):
        if ink is None or n.ink == ink:
            found.setdefault(n.base, []).append(n)
    return found


def unquote(quoted):
    """The text of a tree line's string (host/macos/cli/port.swift, quoted)."""
    out = []
    i = 1
    while i < len(quoted) - 1:
        if quoted[i] != "\\":
            out.append(quoted[i])
            i += 1
        elif quoted[i + 1] == "u":
            end = quoted.index("}", i)
            out.append(chr(int(quoted[i + 3:end], 16)))
            i = end + 1
        else:
            out.append({"n": "\n", "t": "\t", "r": "\r"}.get(quoted[i + 1], quoted[i + 1]))
            i += 2
    return "".join(out)


class Field:
    def __init__(self, m):
        self.x, self.y, self.w, self.h = (round(float(v)) for v in m.groups()[:4])
        self.scroll = (float(m[6] or 0), float(m[7] or 0))
        self.text = unquote(m[8])
        self.more = int(m[9] or 0)  # bytes of the text after those the tree holds
        self.length = int(m[10])
        self.anchor, self.caret = (int(m[11]),) * 2 if m[11] else (int(m[12]), int(m[13]))
        self.flags = m[14].split()


def composer(tree):
    """The composer's field: the one a submit empties."""
    for line in tree.splitlines():
        m = FIELD.search(line)
        if m and "take" in m[14].split():
            return Field(m)
    return None


def carets(px, top=FIELDY):
    """Where a picture shows a caret in the composer's row at top: a column of the row's height in ink."""
    return [x for x in range(FIELDX - 4, FIELDX + 228) if all(max(px(x, y)) < 48 for y in range(top, top + LINE))]


def reference(font, text, weight=MEDIUM):
    """HarfBuzz's glyphs of text, each its id, cluster, pen, dx, dy and advance in font units."""
    pen = 0
    out = []
    for g in shape(font, text.encode(), weight=weight):
        out.append((g["g"], g["cl"], pen, g["dx"], g["dy"], g["ax"]))
        pen += g["ax"]
    return out, pen


def verify(glyphs, nodes):
    """The placements of nodes are the reference glyphs, from one pen: each
    origin a whole unit from where the reference puts it, the same for all.
    Return the row's left and top."""
    got = [g for n in nodes for g in n.glyphs]
    first = glyphs[0][2] if glyphs else 0
    want = [(gid, fixed(pen - first + dx), -fixed(dy)) for gid, cl, pen, dx, dy, ax in glyphs]
    assert [g[0] for g in got] == [w[0] for w in want], ([g[0] for g in got], [w[0] for w in want])
    xs = {g[1] - w[1] for g, w in zip(got, want)}
    ys = {g[2] - w[2] for g, w in zip(got, want)}
    assert len(xs) == 1 and len(ys) == 1, (got, want)
    left, base = xs.pop(), ys.pop()
    assert left % 64 == 0 and base % 64 == 0, (left, base)
    return left // 64, base // 64 - BASE


def stops(text):
    """The editing grapheme boundaries of text in bytes, for the few kinds of
    character these cases use: a mark, joiner or selector joins what is before it."""
    data = text.encode()
    joins = lambda cp: (0x300 <= cp <= 0x36F or 0x20D0 <= cp <= 0x20FF or cp in (0x200C, 0x200D)
                        or 0xFE00 <= cp <= 0xFE0F)
    out = [0]
    b = 0
    for ch in text:
        if b and not joins(ord(ch)):
            out.append(b)
        b += len(ch.encode())
    out.append(len(data))
    return sorted(set(out))


def caretx(glyphs, advance, length, bounds, index):
    """std.text.caretx: the pen at the cluster that starts at index, else a
    share of a ligature's advance by the graphemes before index."""
    i = 0
    while i < len(glyphs):
        gid, cl, pen = glyphs[i][:3]
        j = i + 1
        while j < len(glyphs) and glyphs[j][1] == cl:
            j += 1
        end = length if j == len(glyphs) else glyphs[j][1]
        if index <= cl:
            return pen
        if index < end:
            inside = [b for b in bounds if cl < b <= end]
            before = len([b for b in inside if b <= index])
            right = advance if j == len(glyphs) else glyphs[j][2]
            return pen + (right - pen) * before // len(inside)
        i = j
    return advance


def wrap(glyphs, advance, text, width):
    """std.ui.latin.wrap over the whole line: each row's glyphs, start to end."""
    data = text.encode()
    bounds = set(stops(text))
    out = []
    first = 0
    while first < len(glyphs):
        space = -1
        i = first
        cut = None
        while i < len(glyphs):
            cl = glyphs[i][1]
            j = i + 1
            while j < len(glyphs):
                c = glyphs[j][1]
                if c != cl and c in bounds:
                    break
                j += 1
            right = advance if j == len(glyphs) else glyphs[j][2]
            if j == i + 1 and data[cl] == 32 and i > first:
                space = i
            if (right - glyphs[first][2]) * 880 > width * 64 * 2048:
                cut = (space, space + 1) if space >= 0 else (j, j) if i == first else (i, i)
                break
            i = j
        end, nxt = cut if cut else (i, i)
        out.append((first, end))
        first = nxt
    return out


# Each tuple is a whole editing grapheme, with its requested presentation.
MIXED = [("A", False), ("©︎", False), (" ", False), ("©️", True), (" ", False),
         ("👍🏽", True), (" ", False), ("👩‍💻", True), (" ", False), ("1️⃣", True),
         (" ", False), ("🇸🇪", True), (" ", False), ("🇪🇨", True), ("Z", False)]


def mixed_field(home, name, out, font, cli, key, editing, drawn, focus):
    noto = ROOT / "src/sys/noto-emoji.ttf"
    text = "".join(s for s, _ in MIXED)
    def mixed(graphemes, weight):
        offset = pen = 0
        expected = []
        for color, group in groupby(graphemes, key=lambda item: item[1]):
            span = "".join(cluster for cluster, _ in group).encode()
            for glyph in shape(noto if color else font, span, weight=weight):
                expected.append((int(color), glyph["g"], offset + glyph["cl"], pen, glyph["ax"], glyph["dx"]))
                pen += glyph["ax"]
            offset += len(span)
        return expected, pen

    # tests.emoji shapes at the face's default instance, Regular.
    console, _ = mixed(MIXED, 400)
    loaded = cli("load", "-w", "20", "_build/tests/emoji.g.bin")
    assert "exited with 0" in loaded, loaded
    transcript = cli("console", "-l", "100")
    got = [tuple(map(int, m.groups())) for m in
           re.finditer(r"mixed glyph (\d+) (\d+) (\d+) (\d+) (\d+)", transcript)]
    assert got == [e[:5] for e in console], (got, console)

    # Home's field draws it at the panel's weight, Medium.
    expected, pen = mixed(MIXED, MEDIUM)
    marks = [FIELDX]
    offsets = [0]
    for cluster, _ in MIXED:
        offsets.append(offsets[-1] + len(cluster.encode()))
        at = next((p for _, _, cl, p, _, _ in expected if cl >= offsets[-1]), pen)
        marks.append(FIELDX + pixel(at))

    focus()
    home.paste(name, text)
    editing(text, offsets[-1])
    px = drawn(marks[-1], "mixed-emoji")
    def colors(cluster):
        i = next(i for i, item in enumerate(MIXED) if item[0] == cluster)
        return [px(x, y) for x in range(marks[i], marks[i + 1]) for y in range(FIELDY, FIELDY + LINE)]
    def blue(c):
        return c[2] > c[0] + 50 and c[2] > c[1] + 25
    def yellow(c):
        return c[0] > c[2] + 90 and c[1] > c[2] + 65
    for flag in ("🇸🇪", "🇪🇨"):
        samples = colors(flag)
        assert sum(map(blue, samples)) >= 8 and sum(map(yellow, samples)) >= 8, flag
    assert any(r > g + 70 and r > b + 40 for r, g, b in colors("🇪🇨"))
    assert any(max(c) < 48 for c in colors("Z"))

    # A step is a grapheme: the caret's byte from the tree, where it is drawn from a picture.
    for i in reversed(range(len(MIXED))):
        key(105)
        editing(text, offsets[i])
        drawn(marks[i])
    for i in range(1, len(MIXED) + 1):
        key(106)
        editing(text, offsets[i])
    for count in reversed(range(len(MIXED))):
        key(14)
        editing("".join(s for s, _ in MIXED[:count]), offsets[count])
        # Removing the last grapheme can change its neighbour's kerning.
        _, end = mixed(MIXED[:count], MEDIUM)
        drawn(FIELDX + pixel(end))

    home.paste(name, "A🇸🇪🇪🇨Z")
    editing("A🇸🇪🇪🇨Z", 18)
    key(102)
    key(106)
    for remaining in ("A🇪🇨Z", "AZ"):
        key(111)
        editing(remaining, 1)
    key(107)
    key(14)
    key(14)
    editing("", 0)
    drawn(FIELDX)
    print("Home mixed Inter and Noto: the flags' colors, a caret drawn at each reference advance, "
          "left/right traversal, backspace and forward delete by grapheme")


def exercise(home, name, out):
    def cli(op, *args):
        return home.garden(name, op, *args).stdout

    def tree():
        return cli("tree", "glyphs")

    def console():
        return cli("console", "-l", "400")

    def nodrops():
        said = console()
        assert not any(d in said for d in DROPS), [l for l in said.splitlines() if any(d in l for d in DROPS)]

    def key(code):
        cli("input", f"key {code} down", f"key {code} up")

    def editing(text, caret, anchor=None):
        """Wait until the composer holds text with its caret at that byte, and a selection from anchor if any."""
        def held(t):
            f = composer(t)
            return (f is not None and f.text == text and f.more == 0 and f.length == len(text.encode())
                    and (f.anchor, f.caret) == (caret if anchor is None else anchor, caret))
        return wait(tree, held)

    def drawn(x, stem="caret"):
        shot(stem)
        px = png(out / (stem + ".png"))
        assert carets(px) == [x], (carets(px), x)
        return px

    def focus():
        cli("input", f"move {FIELDX + 2} {FIELDY + 7}", "down left", "up left", "move 800 600")

    def shot(stem):
        cli("shot", "-f", str(out / (stem + ".png")))

    def label(said):
        m = re.search(r"glyph-run at (-?[\d.]+),(-?[\d.]+) [^\n]*\"" + re.escape(said) + '"$', tree(), re.M)
        assert m, said
        return round(float(m[1])), round(float(m[2]))

    font = out / "Garden.ttf"
    font.write_bytes(font_bytes())
    hint = lambda t: HINT.search(t) is not None
    wait(tree, lambda t: composer(t) is not None and hint(t))
    mixed_field(home, name, out, font, cli, key, editing, drawn, focus)

    # The caret and a selection by grapheme, inside the -> ligature too.
    glyphs, advance = reference(font, SAMPLE)
    data = SAMPLE.encode()
    bounds = stops(SAMPLE)
    at = lambda index: FIELDX + pixel(caretx(glyphs, advance, len(data), bounds, index))
    end, mark, space, half = at(len(data)), at(13), at(12), at(11)
    assert len({end, mark, space, half}) == 4, (end, mark, space, half)
    focus()
    home.paste(name, SAMPLE)
    editing(SAMPLE, len(data))
    after = drawn(end, "after")
    middle = FIELDY + LINE // 2
    assert after(end + 3, middle) == after(1250, middle)
    for index, x in ((13, mark), (12, space), (11, half)):
        key(105)
        editing(SAMPLE, index)
        drawn(x)
    cli("input", "key 42 down")
    key(106)
    editing(SAMPLE, 12, anchor=11)
    shot("selected")
    pixel_at = png(out / "selected.png")
    assert carets(pixel_at) == []
    highlight = pixel_at(half, FIELDY)
    assert all(pixel_at(x, FIELDY) == highlight for x in range(half, space))
    assert pixel_at(half - 1, FIELDY) == pixel_at(space + 1, FIELDY)
    # A selection shows no caret: the highlight ends where the ground begins.
    assert highlight != pixel_at(half - 1, FIELDY) == pixel_at(space, FIELDY)
    cli("input", "key 42 up")
    key(106)  # collapse the selection
    for index in (13, len(data)):
        key(106)
        editing(SAMPLE, index)
    key(14)
    editing(SAMPLE[:-2], 13)
    drawn(mark)
    key(28)
    wait(lambda: cli("thread", "read", "2"), lambda t: "Person: AV office -> \n" in t)
    focus()
    home.paste(name, SAMPLE)
    editing(SAMPLE, len(data))
    key(28)
    wait(lambda: cli("thread", "read", "2"), lambda t: "Person: " + SAMPLE + "\n" in t)
    print(f"Home: caret {end} → {mark} → {space} → {half}; selection [{half},{space}) in the -> ligature; "
          "one backspace removed 78 cc 81")

    # Vary a focused field and a wrapped message together. Compare each
    # presented step with the independent host shape at the displayed weight:
    # the message's placements, and where the field's caret is drawn after its text.
    # An agent's bubble here is 196 wide: the panel's 280 less 32, 8/9 of
    # that less its 24 of padding (sys.home.panel, sys.home.look.bubble).
    focus()
    home.paste(name, SAMPLE)
    cli("thread", "say", "2", "W" * 30)
    coverage = {}
    breaks = {}
    previous = None
    for weight in [MEDIUM, *range(600, 901, 100), *range(800, 99, -100), *range(200, MEDIUM + 1, 100)]:
        if previous is not None:
            x, y = label("+" if weight > previous else "-")
            cli("input", f"move {x + 3} {y + 6}", "down left", "up left", "move 800 600")
        previous = weight
        glyphs, advance = reference(font, SAMPLE, weight)
        cx = FIELDX + pixel(advance)
        ws, wadvance = reference(font, "W" * 30, weight)
        expected = wrap(ws, wadvance, "W" * 30, 196)
        def bubbled(t):
            return [row for row in rows(t, WHITE).values() if all(set(n.ids) == {ws[0][0]} for n in row)]
        shown = wait(tree, lambda t: f'"Weight {weight}"' in t and composer(t) and composer(t).text == SAMPLE
                     and [row[0].said for row in bubbled(t)] == ["W" * (b - a) for a, b in expected])
        bubble = bubbled(shown)
        assert [sum(len(n.glyphs) for n in row) for row in bubble] == [b - a for a, b in expected], weight
        lefts = set()
        for (a, b), row in zip(expected, bubble):
            lefts.add(verify(ws[a:b], row)[0])
            assert row[0].said == "W" * (b - a)
        assert len(lefts) == 1
        breaks[weight] = [b - a for a, b in expected]
        px = drawn(cx, f"weight-{weight}")
        ground = px(1250, FIELDY + 8)[0]
        coverage[weight] = sum(ground - px(x, y)[0] for x in range(FIELDX, cx) for y in range(FIELDY, FIELDY + LINE))
    assert coverage[100] < coverage[500] < coverage[900]
    assert breaks[100] != breaks[900]
    print("Home weight 100/500/900 ink and row lengths:",
          [(w, coverage[w], breaks[w]) for w in (100, 500, 900)])
    key(102)
    cli("input", "key 42 down")
    key(107)
    cli("input", "key 42 up")
    key(14)
    editing("", 0)

    # A run's payload is 256 bytes: the row's text, which its first run says,
    # and 12 bytes a placement. The rest of the row's glyphs go in a second run.
    split = "i" * 20 + "x́->"
    glyphs, _ = reference(font, split)
    room = (256 - len(split.encode())) // 12
    assert room < len(glyphs)
    cli("thread", "say", "2", split)
    said = lambda t: next((row for row in rows(t, WHITE).values() if row[0].said == split), None)
    packets = said(wait(tree, said))
    assert [len(n.glyphs) for n in packets] == [room, len(glyphs) - room]
    assert [n.said for n in packets] == [split, None]
    verify(glyphs, packets)
    print(f"Home: the {room} + {len(glyphs) - room} placements match one unsplit HarfBuzz run; the first run says the row")

    # The paragraph wraps at the bubble's width as the display's scale makes
    # the window wide (2560: a bubble 232 wide) and narrow (1280: 196).
    cli("thread", "say", "2", PARAGRAPH)
    glyphs, advance = reference(font, PARAGRAPH)
    for stem, code, width, limit in [("wide", 12, 2560, 232), ("narrow", 13, 1280, 196)]:
        cli("input", "key 125 down", f"key {code} down", f"key {code} up", "key 125 up")
        lines = wrap(glyphs, advance, PARAGRAPH, limit)
        said = [PARAGRAPH.encode()[glyphs[a][1]:(glyphs[b][1] if b < len(glyphs) else len(PARAGRAPH.encode()))].decode()
                for a, b in lines]
        shown = wait(tree, lambda t: f": {width}x" in t and all(f'"{s}"' in t for s in said))
        found = rows(shown, WHITE)
        # The newest bubble's rows: the last that say the lines.
        ys = [max(y for y, row in found.items() if row[0].said == s) for s in said]
        assert all(b == a + LINE for a, b in zip(ys, ys[1:])), ys
        shot(stem)
        pixel_at = png(out / (stem + ".png"))
        for y, (a, b), text in zip(ys, lines, said):
            row = found[y]
            assert row[0].said == text, (row[0].said, text)
            x, top = verify(glyphs[a:b], row)
            right = max(n.x + n.w for n in row)
            ink = [(p, q) for p in range(x - 4, min(x + limit + 4, width)) for q in range(top, top + LINE)
                   if min(pixel_at(p, q)) > 130]
            assert ink and all(min(n.x for n in row) <= p < right for p, q in ink)
            print(f"{stem} {text!r}: bounds [{x},{right}) at y={top}, ink {min(ink)[0]}..{max(ink)[0]}")

    # x, a non-joiner and a fallback combining arrow are one grapheme. With
    # as many W before it as leave room for x alone in this 196-unit bubble,
    # the whole grapheme moves to the next row together.
    grapheme = "x‌⃗"
    fits = lambda s: reference(font, s)[1] * 880 <= 196 * 64 * 2048
    count = max(n for n in range(1, 40) if fits("W" * n + "x"))
    assert not fits("W" * count + grapheme), "the marks have no advance: pick another grapheme"
    prefix = "W" * count
    cli("thread", "say", "2", prefix + grapheme)
    glyphs, _ = reference(font, prefix + grapheme)
    ids = [g[0] for g in glyphs[count:]]

    def marked_row(t):
        return next((row for row in rows(t, WHITE).values() if [g for n in row for g in n.ids] == ids), None)

    shown = wait(tree, marked_row)
    marked = marked_row(shown)
    _, top = verify(glyphs[count:], marked)
    before = rows(shown, WHITE)[top + BASE - LINE]
    verify(glyphs[:count], before)
    print(f"Home: x, non-joiner and combining arrow moved to the next row together after {count} W")

    # Start a new thread with a full composer. Its 32-byte title boundary
    # falls between the two bytes of é. Verify both objects through the gateway.
    x, y = label("New thread")
    cli("input", f"move {x + 3} {y + 6}", "down left", "up left")
    focus()
    key(102)
    cli("input", "key 42 down")
    key(107)
    cli("input", "key 42 up")
    title = "1" * 31
    full = title + "é" + "W" * 223
    assert len(full.encode()) == 256
    home.paste(name, full)
    # The field's rows made its box higher, and the tree holds the first 244 bytes of its text.
    held = lambda t: composer(t) is not None and composer(t).length == 256 and composer(t).caret == 256
    filled = composer(wait(tree, held))
    assert filled.text == full[:243] and filled.more == 12 and filled.h > 40, (filled.text, filled.more, filled.h)
    key(28)
    wait(lambda: cli("thread", "read", "3"), lambda t: "Person: " + full + "\n" in t)
    assert re.search(r"^thread 3: [^\n]+: " + title + "$", cli("thread", "list"), re.MULTILINE)
    print("Home: 256-byte paste stored intact; derived title ends at byte 31")

    # Past the kit's 4,096 elements the panel shows the newest messages that
    # fit whole, says how many earlier ones it left out, and keeps the composer.
    earlier = re.compile(r'"\d+ earlier messages? (is|are) not shown"')
    for _ in range(2):
        cli("thread", "say", "3", "\n" * 2100)
    wait(tree, lambda t: earlier.search(t) and hint(t))
    nodrops()
    focus()
    home.paste(name, "composer still here")
    key(28)
    wait(lambda: cli("thread", "read", "3"), lambda t: "Person: composer still here\n" in t)
    print("Home: composer submitted after two 2,100-line-feed messages")

    # A run for every face change: Inter and Noto alternate at each glyph,
    # past what the compositor's 4,096 nodes hold for three such messages.
    # Retain the newest bubbles that fit as a whole, with the visible tail.
    for ending in ("ONE", "TWO", "END"):
        cli("thread", "say", "3", "A⌚" * 900 + ending)
    tail = [g[0] for g in reference(font, "END")[0]]
    def latest_visible(t):
        visible = [gid for n in runs(t) if 40 <= n.y < 700 for gid in n.ids]
        return (earlier.search(t) and hint(t) and
                any(visible[i:i + len(tail)] == tail for i in range(len(visible))))
    wait(tree, latest_visible)
    nodrops()
    print("Home: densest alternating faces retain the newest visible message and composer")

    shown_last = lambda word: re.compile(r'glyph-run at \S+ \S+ visible \S+ [1-9]\d*x[1-9]\d* color \w+ [^"\n]*"' + word + '"$', re.M)
    cli("thread", "note", "3", "x\n" * 1300 + "LAST")
    wait(tree, lambda t: shown_last("LAST").search(t) and hint(t))
    nodrops()
    print("Home: a note of 1,301 lines after mixed bubbles retains its visible last line")

    # A note's line as wide as the panel's room, 248, with a space in it,
    # is one row: it wraps only where it is wider.
    room = 280 - 32
    width = lambda s: reference(font, s)[1]
    ys = max(n for n in range(1, 60) if width("x" * 16 + " " + "y" * n) * 880 <= room * 64 * 2048)
    row = "x" * 16 + " " + "y" * ys
    assert width(row + "y") * 880 > room * 64 * 2048
    cli("thread", "note", "3", (row + "\n") * 70 + "EDGE")
    wait(tree, lambda t: f'"{row}"' in t and shown_last("EDGE").search(t))
    nodrops()
    print(f"Home: a note line {pixel(width(row))} wide in a room of {room} is one row")

    # Three long ASCII notes plus five notes of emoji lines fit together.
    # Admit each whole note and the composer within the scene budget.
    for i in range(8):
        body = "a\n" * 1000 if i < 3 else ("😀" * 9 + "\n") * 103
        cli("thread", "note", "3", body + f"MARK{i}")
    shown = wait(tree, lambda t: '"MARK7"' in t)
    assert all(f'"MARK{i}"' in shown for i in range(8))
    assert hint(shown)
    nodrops()
    print("Home: all eight wrapped notes and the composer fit without drops")


if __name__ == "__main__":
    out = Path(sys.argv[1]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    name = "latin-" + uuid4().hex[:8]
    home = Home(ROOT / "_build", False)
    apps = ["home.g", "gateway", "source", "gpu", "clipboard.g"]
    began = time.monotonic()
    try:
        subprocess.run([home.cli, "boot", "-n", name, "offscreen=1", "incognito=1", "service=0", "home=0",
                        "gateway=1", "source=2", "gpu=3", "clipboard=4",
                        *[f"_build/apps/{app}.bin" for app in apps]], cwd=ROOT, check=True,
                       stdin=subprocess.DEVNULL)
        try:
            exercise(home, name, out)
        finally:
            subprocess.run([home.cli, "halt", "-n", name], cwd=ROOT, stdin=subprocess.DEVNULL)
    finally:
        home.close()
    print(f"home-latin: passed in {time.monotonic() - began:.0f} s")
