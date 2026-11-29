"""Compare the real Garden RGB display capture and its alpha panel with HarfBuzz/Cairo."""
import argparse
import subprocess
import tempfile
from pathlib import Path

from fontTools.ttLib import TTFont
from fontTools.ttLib.tables.C_P_A_L_ import Color
from PIL import Image, ImageChops, ImageStat

GLYPHS = ("🔮", "🇸🇪", "🇪🇨")
# Interior samples across both crystal-ball gradients, the flag shading and the crest.
PROBES = (
    ((48, 30), (87, 49), (60, 90), (60, 116), (42, 128)),
    ((20, 55), (65, 55), (95, 58), (130, 90)),
    ((80, 55), (80, 68), (78, 78)),
)


def linear(byte):
    c = byte / 255
    return round(255 * (c / 12.92 if c <= .04045 else ((c + .055) / 1.055) ** 2.4))


def srgb(byte):
    c = byte / 255
    return round(255 * (12.92 * c if c <= .0031308 else 1.055 * c ** (1 / 2.4) - .055))


def reference(font, glyph, em, directory):
    # Cairo interpolates and blends in target channels. Supply linear RGB in
    # those channels and encode once after compositing. Its palette is 8-bit.
    png = directory / "reference.png"
    subprocess.run(["hb-view", "--paint", "--logical", "--margin=0", "--background=none",
                    f"--font-size={em * 4}", "-o", str(png), str(font), glyph], check=True)
    size = (160, 150 if em == 128 else 30)
    with Image.open(png) as image:
        rgba = image.convert("RGBa").crop((0, 0, size[0] * 4, size[1] * 4))
    rgba = rgba.resize(size, Image.Resampling.BOX)
    r, g, b, alpha = rgba.split()
    black = Image.merge("RGB", (r, g, b))
    white = ImageChops.add(black, ImageChops.invert(alpha).convert("RGB"))
    return black.point(srgb), white.point(srgb), alpha


def check(panel, refs, col, em):
    ink, paper, alpha = refs
    x, y = col * 160, 0 if em == 128 else 150
    box = (x, y, x + ink.width, y + ink.height)
    got = [panel.crop((box[0], box[1] + k*180, box[2], box[3] + k*180)) for k in range(3)]
    actual_alpha = got[2].getchannel("R")
    assert all(ImageChops.difference(actual_alpha, c).getbbox() is None for c in got[2].split())
    a, b = alpha.getbbox(), actual_alpha.getbbox()
    assert a and b and all(abs(u-v) <= 1 for u, v in zip(a, b)), (GLYPHS[col], em, a, b)
    mask = ImageChops.lighter(actual_alpha, alpha).point(lambda value: 255 if value else 0)
    alpha_error = ImageStat.Stat(ImageChops.difference(actual_alpha, alpha), mask).mean[0]
    limit = 2 if em == 128 else 5
    assert alpha_error <= limit, (GLYPHS[col], em, "alpha", alpha_error)
    errors = []
    for image, expected in zip(got, (ink, paper)):
        diff = ImageChops.difference(image, expected)
        clear = ImageChops.invert(mask).convert("RGB")
        # Alpha rounds to zero below half an 8-bit level. At black the sRGB
        # transfer can still encode 6 levels of premultiplied linear color.
        assert max(high for _, high in ImageChops.multiply(diff, clear).getextrema()) <= 6
        error = max(ImageStat.Stat(diff, mask).mean)
        errors.append(error)
        assert error <= (5 if em == 128 else 8), (GLYPHS[col], em, "RGB", error)
        if em == 128:
            for at in PROBES[col]:
                assert max(diff.getpixel(at)) <= 8, (GLYPHS[col], at, diff.getpixel(at))
            if col == 2:
                crest = ImageStat.Stat(diff.crop((56, 42, 105, 102))).mean
                assert max(crest) <= 7, ("Ecuador coat of arms", crest)
    print(f"{GLYPHS[col]} {em:3d} px/em  mean alpha error {alpha_error:.2f}, "
          f"worst channel mean on black {errors[0]:.2f}, white {errors[1]:.2f}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("frame", type=Path)
    parser.add_argument("--font", type=Path, default=Path(__file__).with_name("Noto-subset.ttf"))
    args = parser.parse_args()
    with Image.open(args.frame) as img:
        assert img.width >= 480 and img.height >= 540
        left, top = (img.width - 480) // 2, (img.height - 540) // 2
        panel = img.convert("RGB").crop((left, top, left + 480, top + 540))
    with tempfile.TemporaryDirectory() as tmp:
        directory = Path(tmp)
        font = TTFont(args.font)
        for palette in font["CPAL"].palettes:
            for i, c in enumerate(palette):
                palette[i] = Color(*(linear(v) for v in c[:3]), c.alpha)
        font.save(directory / "linear.ttf")
        for em in (128, 24):
            for col, glyph in enumerate(GLYPHS):
                check(panel, reference(directory / "linear.ttf", glyph, em, directory), col, em)


if __name__ == "__main__":
    main()
