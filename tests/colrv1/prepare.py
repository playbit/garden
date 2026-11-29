"""Compile the three COLR graphs to a test cell's vector fixture."""
import base64
import json
import struct
import sys
from pathlib import Path

from fontTools.misc.bezierTools import splitQuadratic
from fontTools.misc.transform import Identity
from fontTools.pens.basePen import BasePen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont
from fontTools.ttLib.tables.otTables import PaintFormat, CompositeMode

HERE = Path(__file__).resolve().parent
FONT = TTFont(HERE / "Noto-subset.ttf")
GLYFS = FONT.getGlyphSet()
COLR = FONT["COLR"].table
ROOTS = {r.BaseGlyph: r.Paint for r in COLR.BaseGlyphList.BaseGlyphPaintRecord}
# Reindexed by hb-subset. hb-shape the three sequences in this order.
GLYPHS = [4, 11, 7]


def line(a, b):
    return a, ((a[0] + b[0]) / 2, (a[1] + b[1]) / 2), b


class Curves(BasePen):
    def __init__(self):
        super().__init__(GLYFS)
        self.contours = []

    def _moveTo(self, p):
        self.first = p
        self.contours.append([])

    def _lineTo(self, p):
        a = self._getCurrentPoint()
        if a != p:
            self.contours[-1].append(line(a, p))

    def _qCurveToOne(self, b, c):
        self.contours[-1].append((self._getCurrentPoint(), b, c))

    def _closePath(self):
        self._lineTo(self.first)


def bounds(contours):
    points = [p for contour in contours for curve in contour for p in curve]
    return (*map(min, zip(*points)), *map(max, zip(*points)))


def half(contours, axis, cut, lower):
    """Clip closed quadratic contours to a half plane. Join gaps along the cut."""
    result = []
    for contour in contours:
        kept = []
        for curve in contour:
            for a, b, c in splitQuadratic(*curve, cut, bool(axis)):
                mid = (a[axis] + 2 * b[axis] + c[axis]) / 4
                if (mid < cut) != lower:
                    continue
                if kept and kept[-1][2] != a:
                    kept.append(line(kept[-1][2], a))
                kept.append((a, b, c))
        if kept:
            if kept[-1][2] != kept[0][0]:
                kept.append(line(kept[-1][2], kept[0][0]))
            result.append(kept)
    return result


def pieces(contours, depth=0):
    if not any(contours):
        return
    x, y, r, t = bounds(contours)
    if x == r or y == t:
        return
    # Count a conservative upper bound on segments after G splits at extrema.
    count = sum(1 + sum(b[k] < min(a[k], c[k]) or b[k] > max(a[k], c[k])
                        for k in (0, 1)) for contour in contours for a, b, c in contour)
    if count <= 256:
        yield [edge for contour in contours for edge in contour]
        return
    if depth >= 24:
        raise ValueError("outline cannot fit the quadratic preparer")
    axis = int(t - y > r - x)
    cut = ((y + t) if axis else (x + r)) / 2
    for lower in (True, False):
        yield from pieces(half(contours, axis, cut, lower), depth + 1)


def f32(*values):
    return list(struct.unpack("<" + "I" * len(values), struct.pack("<" + "f" * len(values), *values)))


def color(index, alpha):
    c = FONT["CPAL"].palettes[0][index]
    return [c.red | c.green << 8 | c.blue << 16 | c.alpha << 24, *f32(alpha)]


class Program:
    def __init__(self):
        # Addresses are word offsets. Address zero denotes an unmasked fill.
        self.data = [0] * 4
        self.geometry = []
        self.masks = {}
        self.brushes = {}
        self.commands = {}

    def add(self, words):
        off = len(self.data)
        self.data.extend(words)
        return off

    def mask(self, name, transform):
        key = name, transform
        if key not in self.masks:
            pen = Curves()
            GLYFS[name].draw(TransformPen(pen, transform))
            blocks = list(pieces(pen.contours))
            # G writes an atlas address and four bounds into each piece record.
            first = self.add([len(blocks)] + [0] * (5 * len(blocks)))
            for i, curves in enumerate(blocks):
                self.geometry.extend([first + 1 + 5 * i, len(curves)])
                for curve in curves:
                    for x, y in curve:
                        self.geometry.extend(f32(x, y))
            self.masks[key] = first, bounds(pen.contours) if blocks else ()
        return self.masks[key]

    def brush(self, p, transform):
        kind = PaintFormat(p.Format)
        if kind == PaintFormat.PaintTransform:
            return self.brush(p.Paint, transform.transform(p.getTransform()))
        if kind == PaintFormat.PaintSolid:
            words = [0, *color(p.PaletteIndex, p.Alpha)]
        else:
            stops = p.ColorLine.ColorStop
            assert p.ColorLine.Extend.name == "PAD"
            if kind == PaintFormat.PaintLinearGradient:
                # Project onto p0->p1 parallel to p0->p2 in paint space.
                x, y = p.y2 - p.y0, p.x0 - p.x2
                div = x * (p.x1 - p.x0) + y * (p.y1 - p.y0)
                co = [x / div, y / div, -(x * p.x0 + y * p.y0) / div]
                words = [1, len(stops), *f32(*transform.inverse(), *co)]
            elif kind == PaintFormat.PaintRadialGradient:
                # Both crystal-ball gradients have concentric circles.
                assert (p.x0, p.y0, p.r0) == (p.x1, p.y1, 0) and p.r1 > 0
                words = [2, len(stops), *f32(*transform.inverse(), p.x0, p.y0, p.r1)]
            else:
                raise ValueError(kind)
            for s in stops:
                words.extend([*f32(s.StopOffset), *color(s.PaletteIndex, s.Alpha)])
        key = tuple(words)
        if key not in self.brushes:
            self.brushes[key] = self.add(words)
        return self.brushes[key]

    def walk(self, p, transform, ops):
        kind = PaintFormat(p.Format)
        if kind == PaintFormat.PaintColrLayers:
            for child in p.iterPaintSubTables(COLR):
                self.walk(child.value, transform, ops)
        elif kind == PaintFormat.PaintTransform:
            self.walk(p.Paint, transform.transform(p.getTransform()), ops)
        elif kind == PaintFormat.PaintComposite:
            # Save the parent, evaluate backdrop and source on transparent black.
            ops.append((1, None))
            self.walk(p.BackdropPaint, transform, ops)
            ops.append((1, None))
            self.walk(p.SourcePaint, transform, ops)
            mode = {CompositeMode.SRC_IN: 2, CompositeMode.SOFT_LIGHT: 3}[p.CompositeMode]
            ops.append((mode, None))
        else:
            mask, box = 0, None
            if kind == PaintFormat.PaintGlyph:
                mask, box = self.mask(p.Glyph, transform)
                if not box:
                    return
                p = p.Paint
            brush = self.brush(p, transform)
            key = mask, brush
            if key not in self.commands:
                self.commands[key] = self.add(key)
            ops.append((self.commands[key], box))

    def compile(self, i, name):
        ops = []
        self.walk(ROOTS[name], Identity, ops)
        depth = 0
        for op, _ in ops:
            if op == 1:
                depth += 1
            elif op in (2, 3):
                depth -= 2
            assert 0 <= depth <= 8, "composite stack capacity"
        assert depth == 0
        clip = COLR.ClipList.clips[name]
        assert 0 <= clip.xMin < clip.xMax <= 1280 and -330 <= clip.yMin < clip.yMax <= 950
        # For a 24 px em the half-pixel footprint is < 22 design units.
        # Each tile keeps the graph's original command order and group operators.
        tile = 80
        directory = self.add([0] * (16 * 16 + 1))
        for y in range(16):
            for x in range(16):
                self.data[directory + y * 16 + x] = len(self.data)
                lo, bottom = x * tile - 22, 950 - (y + 1) * tile - 22
                hi, top = (x + 1) * tile + 22, 950 - y * tile + 22
                for op, box in ops:
                    if box is None or (box[0] <= hi and box[1] <= top and box[2] >= lo and box[3] >= bottom):
                        self.data.append(op)
        self.data[directory + 256] = len(self.data)
        self.data[i] = self.add([directory, *f32(clip.xMin, clip.yMin, clip.xMax, clip.yMax)])
        print(name, len(ops), "commands")


def emit(out, name, words):
    data = struct.pack("<" + "I" * len(words), *words)
    out.write(f"const {name.upper()} int = {len(data)}\n\n")
    chunks = [data[i:i + 4096] for i in range(0, len(data), 4096)]
    out.write(f"fn {name} dst view byte = {{\n")
    for i in range(0, len(chunks), 12):
        out.write(f"  {name}{i} dst\n")
    out.write("}\n")
    for i, block in enumerate(chunks):
        if i % 12 == 0:
            out.write(f"\nfn {name}{i} dst view byte = {{\n")
        encoded = base64.a85encode(block).decode("ascii")
        out.write(f"  std.text.inter.unpack dst {i * 4096} {json.dumps(encoded)}\n")
        if i % 12 == 11 or i == len(chunks) - 1:
            out.write("}\n")


if __name__ == "__main__":
    program = Program()
    for i, gid in enumerate(GLYPHS):
        program.compile(i, FONT.getGlyphName(gid))
    with Path(sys.argv[1]).open("w") as out:
        emit(out, "paints", program.data)
        emit(out, "curves", program.geometry)
        shader = (HERE / "paint.wgsl").read_text()
        out.write(f"\nconst SHADER str = {json.dumps(shader)}\n")
