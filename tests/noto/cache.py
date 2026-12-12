"""Exercise two font identities, cold at 20 px/em and warm at 40, in the Garden GPU guest."""
import base64
import io
import json
import shutil
import struct
import subprocess
import tempfile
from pathlib import Path

from PIL import Image

from check import compare
from fontTools.colorLib.builder import buildCOLR, buildCPAL
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib.tables.otTables import CompositeMode, PaintFormat

ROOT = Path(__file__).resolve().parents[2]


def square_font():
    # A separate 2048-upem face. Glyph 37 is a green square, while Noto's
    # glyph 37 is its copyright symbol. Neither face's name selects a renderer.
    names = [".notdef", "square"] + [f"reserved{i}" for i in range(2, 37)] + ["color", "large", "overlap", "empty", "sorted", "unsorted", "noStops", "rotated", "clipped",
                "flatRadial", "redRadial", "unmaskedFlat", "highAlpha", "lowStops", "rotatedFlat", "rotatedUnmasked", "thinRadial"]
    fb = FontBuilder(2048, isTTF=True)
    fb.setupGlyphOrder(names)
    fb.setupCharacterMap({0x25A0: "color"})
    pen = TTGlyphPen(None)
    pen.moveTo((256, 256))
    for point in ((256, 1792), (1792, 1792), (1792, 256)):
        pen.lineTo(point)
    pen.closePath()
    fb.setupGlyf({name: pen.glyph() if name == "square" else TTGlyphPen(None).glyph() for name in names})
    fb.setupHorizontalMetrics({name: (2048, 0) for name in names})
    fb.setupHorizontalHeader(ascent=2048, descent=0)
    fb.setupNameTable({"familyName": "Garden Cache Square", "styleName": "Regular"})
    fb.setupOS2()
    fb.setupPost()
    fb.font["CPAL"] = buildCPAL([[(0, 1, 0, 1), (1, 0, 0, 1)]])
    green = {"Format": PaintFormat.PaintSolid, "PaletteIndex": 0, "Alpha": 1.0}
    square = {"Format": PaintFormat.PaintGlyph, "Glyph": "square", "Paint": green}
    root = {"Format": PaintFormat.PaintComposite, "CompositeMode": CompositeMode.SRC_IN,
            "SourcePaint": green, "BackdropPaint": square}
    large = {"Format": PaintFormat.PaintTransform, "Paint": square,
             "Transform": (8., 0., 0., 8., 0., 0.)}
    shifted = {"Format": PaintFormat.PaintTranslate, "Paint": square, "dx": 1024, "dy": 0}
    overlap = {"Format": PaintFormat.PaintComposite, "CompositeMode": CompositeMode.SRC_IN,
               "SourcePaint": shifted, "BackdropPaint": square}
    empty = dict(overlap, SourcePaint=dict(shifted, dx=2048))
    def gradient(stops):
        return dict(square, Paint={"Format": PaintFormat.PaintLinearGradient,
                                   "ColorLine": {"Extend": 0, "ColorStop": stops},
                                   "x0": 0, "y0": 0, "x1": 1536, "y1": 0, "x2": 0, "y2": 1536})

    stops = [(0, 0, 1), (.5, 0, 1), (.5, 1, 1), (1, 1, 1)]
    no_stops = dict(root, CompositeMode=CompositeMode.SRC_OVER, SourcePaint=gradient([]))
    rotated = dict(square, Paint={"Format": PaintFormat.PaintRotate, "Paint": green, "angle": 10})

    def radial(alpha=1.):
        return {"Format": PaintFormat.PaintRadialGradient, "ColorLine": {"Extend": 0, "ColorStop": [(0, 1, alpha), (1, 1, alpha)]},
                "x0": 768, "y0": 1024, "r0": 0, "x1": 768, "y1": 1024, "r1": 1024}

    def affine(paint, matrix):
        return {"Format": PaintFormat.PaintTransform, "Paint": paint, "Transform": (*matrix, 0., 0.)}

    def overlay(paint, masked=True):
        return dict(root, CompositeMode=CompositeMode.SRC_OVER, SourcePaint=dict(square, Paint=paint) if masked else paint)

    red = radial()
    flat = {"Format": PaintFormat.PaintScale, "Paint": red, "scaleX": 0., "scaleY": 1.}
    rotation = (65287/65536, 5712/65536, -5712/65536, 65287/65536)
    rotated_flat = affine(dict(flat, Paint=affine(red, rotation)), rotation)
    thin = affine(red, (1. + 1/65536, 1., 1., 1. - 1/65536))
    glyphs = {"color": root, "large": large, "overlap": overlap, "empty": empty, "sorted": gradient(stops),
              "unsorted": gradient([stops[i] for i in (3, 1, 0, 2)]), "noStops": no_stops, "rotated": rotated, "clipped": root,
              "flatRadial": overlay(flat), "redRadial": overlay(dict(flat, scaleX=1.)), "unmaskedFlat": overlay(flat, masked=False),
              "highAlpha": dict(square, Paint=dict(green, Alpha=1. + 1/16384)), "lowStops": overlay(radial(-1/16384)),
              "rotatedFlat": overlay(rotated_flat), "rotatedUnmasked": overlay(rotated_flat, masked=False), "thinRadial": overlay(thin)}
    fb.font["COLR"] = buildCOLR(glyphs, version=1, glyphMap=fb.font.getReverseGlyphMap(),
                                clipBoxes={"clipped": (0, 256, 1536, 1792)})
    fb.font.recalcTimestamp = False
    fb.font["head"].created = fb.font["head"].modified = 3800000000
    out = io.BytesIO()
    fb.save(out)
    return out.getvalue()


def pixels(console, gid):
    prefix = f"sample {gid} "
    rows = [line[len(prefix):] for line in console.splitlines() if line.startswith(prefix)]
    actual = bytes.fromhex("".join(rows))
    assert len(actual) == 50*48*8, (gid, len(actual))
    return actual


def pixel(data, x, y):
    return struct.unpack_from("<4e", data, 8*(y*50+x))


def compare_pixels(console, gid):
    # Convert linear premultiplied Display P3 to the reference planes.
    actual = pixels(console, gid)
    black, white, alpha = bytearray(), bytearray(), bytearray()

    def srgb(x):
        x = max(0, min(x, 1))
        return round(255 * (12.92*x if x <= .0031308 else 1.055*x**(1/2.4)-.055))

    for r, g, b, a in struct.iter_unpack("<4e", actual):
        rgb = (1.224745*r-.224904*g, -.042058*r+1.042081*g, -.019642*r-.078655*g+1.098537*b)
        black.extend(srgb(c) for c in rgb)
        white.extend(srgb(c+1-a) for c in rgb)
        alpha.append(round(255*min(a, 1)))
    ref = subprocess.check_output([ROOT/"_build/noto/reference", ROOT/"_build/noto/Noto-COLRv1.ttf", "32", str(gid)])
    size = (50, 48)
    area = size[0]*size[1]
    expected = [Image.frombytes("RGB", size, ref[:3*area]), Image.frombytes("RGB", size, ref[3*area:6*area]),
                Image.frombytes("L", size, ref[6*area:])]
    observed = [Image.frombytes("RGB", size, bytes(black)), Image.frombytes("RGB", size, bytes(white)),
                Image.frombytes("L", size, bytes(alpha)).convert("RGB")]
    ae, ce, bounds, local = compare(observed, expected, 32)
    assert ae <= 5 and ce <= 2 and bounds <= 1 and local <= 12, (gid, ae, ce, bounds, local)
    print(f"glyph {gid} matched HarfBuzz/Cairo at 32 px/em")


def main():
    subprocess.run(["gmake", "_build/noto/reference"], cwd=ROOT, check=True)
    with tempfile.TemporaryDirectory(dir=ROOT/"_build") as folder:
        work = Path(folder)
        origin = work/"origin"
        subprocess.run(["python3", ROOT/"tests/installed-blobs/build.py", origin,
                        ROOT/"_build/noto/Noto-COLRv1.ttf"], check=True)
        src = work/"src"
        shutil.copytree(ROOT/"src", src)
        app = src/"tests"/"colorcache"
        app.mkdir()
        shutil.copyfile(ROOT/"tests/noto/object.g", src/"tests/fontobject.g")
        shutil.copyfile(ROOT/"tests/noto/unpack.g", src/"tests/fontfixture.g")
        shutil.copyfile(ROOT/"tests/noto/cache.g", app.with_suffix(".g"))
        font = square_font()
        packed = base64.a85encode(font + bytes(-len(font) % 4)).decode("ascii")
        (app/"fixture.g").write_text(f"const SIZE int = {len(font)}\nfn bytes dst view byte = {{\n"
                                     f"  tests.fontfixture.unpack dst 0 {json.dumps(packed)}\n}}\n")
        with (work/"cell.c").open("wb") as generated:
            subprocess.run([ROOT/"tools/build-app.sh", "--emit", ROOT/"_build/lang", src, "tests.colorcache.main"],
                           cwd=ROOT, stdout=generated, check=True)
        subprocess.run([ROOT/"_build/app-backend", "--direct", ROOT/"_build/app.env", work/"cell.c", work],
                       cwd=ROOT, check=True)
        run = subprocess.run(["./run.sh", "incognito=1", "gpu=0", "fs=2", "fsclient=3", "_build/apps/gpu.g.bin",
                              str((work/"app.bin").relative_to(ROOT)), str((origin/"fs.g.bin").relative_to(ROOT)),
                              str((origin/"done.bin").relative_to(ROOT))], cwd=ROOT,
                             capture_output=True, text=True, timeout=120)
        console = run.stdout + run.stderr
        required = ("color cache: 20 px/em", "color cache: 40 px/em", "evicted and reloaded",
                    "prepared all 4012 Noto base glyphs", "bedrock: cell 1: exit 0:")
        if run.returncode or not all(message in console for message in required):
            raise RuntimeError("\n".join(line for line in console.splitlines() if not line.startswith("sample ")))
        for gid in (1743, 3830, 3766):
            compare_pixels(console, gid)
        gradient = pixels(console, 41)
        assert gradient == pixels(console, 42), "unordered color stops changed the gradient"
        left, right = pixel(gradient, 14, 24), pixel(gradient, 22, 24)
        assert left[1] > left[0] and right[0] > right[1] and left[3] == right[3] == 1
        square = pixels(console, 37)
        clipped = pixels(console, 45)
        for a, b in zip(struct.iter_unpack("<e", square), struct.iter_unpack("<e", clipped)):
            assert abs(a[0] - b[0]) < .002, "coincident clip changed the square"
        assert square == pixels(console, 43), "a zero-stop overlay changed the backdrop"
        for gid in (46, 48, 51, 52):
            assert square == pixels(console, gid), f"collapsed radial gradient {gid} changed the backdrop"
        red = pixel(pixels(console, 47), 12, 24)
        assert red[0] > red[1] and red[3] == 1, "full-scale radial control did not draw"
        assert pixels(console, 47) == pixels(console, 53), "invertible thin transform lost its red PAD fill"
        for gid in (49, 50):
            assert square == pixels(console, gid), f"paint alpha outside [0,1] changed the square for {gid}"
        assert square == pixels(console, 0), "large scroll changed the fractional placement"
        assert abs(pixel(square, 6, 24)[3] - .875) < .002
        print("Fractional and scrolled placement, PAD stops, collapsed radial overlays and clamped alpha passed")
        print("\n".join(line for line in console.splitlines() if line.startswith("color cache:")))


if __name__ == "__main__":
    main()
