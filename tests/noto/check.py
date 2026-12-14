"""Compare every original COLRv1 glyph ID against an independent full-face render."""
import argparse
import concurrent.futures
import json
import subprocess

from PIL import Image, ImageChops, ImageStat

from render import COLUMNS, FONT, OUT, inventory

# Interior samples in the 128 px/em tiles, relative to the upper left.
# The baseline origin is (24, 136). Both flags have isolated composites.
PROBES = {
    1743: ("crystal ball gradients", [(72, 47), (111, 66), (84, 107), (84, 133), (66, 145)]),
    3966: ("Sweden shading", [(44, 72), (89, 72), (119, 75), (154, 107)]),
    3830: ("Ecuador crest", [(104, 72), (104, 85), (102, 95)]),
}


def detail(gid, em, alpha, differences):
    name, points = PROBES[gid]
    center = (104, 89) if em == 128 else (26, 22)
    corner = (24, 17) if em == 128 else (6, 4)
    if alpha.getpixel(center) != 255 or alpha.getpixel(corner) != 0:
        raise ValueError(f"{name} mask should be opaque at {center} and clear at {corner}")
    if em == 128:
        for background, diff in zip(("black", "white"), differences):
            for point in points:
                error = diff.getpixel(point)
                if max(error) > 8:
                    raise ValueError(f"{name} on {background} at {point}: RGB error {error}")
            if gid == 3830:
                crest = ImageStat.Stat(diff.crop((80, 59, 129, 119))).mean
                if max(crest) > 7:
                    raise ValueError(f"Ecuador coat of arms on {background}: mean RGB error {crest}")


def compare(gid, images, expected, em):
    alpha = images[2].getchannel("R")
    for channel in images[2].split()[1:]:
        if ImageChops.difference(alpha, channel).getbbox():
            raise ValueError("alpha panel is not grayscale")
    differences = [ImageChops.difference(actual, ref) for actual, ref in zip(images[:2], expected[:2])]
    if gid in PROBES:
        detail(gid, em, alpha, differences)
    ref_alpha = expected[2]
    mask = ImageChops.lighter(alpha, ref_alpha).point(lambda n: 255 if n else 0)
    outside = ImageChops.invert(mask)
    # Alpha is stored linearly; an alpha below 0.5/255 rounds to zero
    # while the same premultiplied value on black encodes up to 6/255 in sRGB.
    for diff, limit in ((images[0], 6), (ImageChops.invert(images[1]), 0)):
        if any(ImageChops.multiply(channel, outside).getextrema()[1] > limit for channel in diff.split()):
            raise ValueError("color outside the alpha bounds")
    abox, bbox = alpha.getbbox(), ref_alpha.getbbox()
    bounds = max(abs(a-b) for a, b in zip(abox, bbox)) if abox and bbox else (0 if abox == bbox else 999)
    if not mask.getbbox():
        assert images[0].getbbox() is None and ImageChops.invert(images[1]).getbbox() is None
        return 0, 0, bounds, 0
    ae = ImageStat.Stat(ImageChops.difference(alpha, ref_alpha), mask).mean[0]
    ce = max(max(ImageStat.Stat(diff, mask).mean) for diff in differences)
    # Average over 1/16 em squares. A small emblem or a digit can disappear
    # inside a much larger, otherwise correct area of color.
    local = max(hi for diff in differences for _, hi in diff.reduce(em//16).getextrema())
    return ae, ce, bounds, local


def check_sheet(number, gids):
    rows = []
    with Image.open(OUT/"sheets"/f"{number}.png") as frame:
        assert frame.size == (1200, 720)
        panel = frame.convert("RGB")
    for em, top in ((128, 0), (32, 192)):
        w, h = em*25//16, em*3//2
        raw = subprocess.check_output([OUT/"reference", FONT, str(em), *map(str, gids)])
        area = w*h
        assert len(raw) == len(gids)*area*7
        for slot, gid in enumerate(gids):
            x = slot*w
            actual = [panel.crop((x, y, x+w, y+h)) for y in range(top, 720, 240)]
            data = raw[slot*area*7:(slot+1)*area*7]
            ref = [Image.frombytes("RGB", (w,h), data[:3*area]),
                   Image.frombytes("RGB", (w,h), data[3*area:6*area]),
                   Image.frombytes("L", (w,h), data[6*area:])]
            try:
                rows.append((gid, em, *compare(gid, actual, ref, em)))
            except ValueError as error:
                raise ValueError(f"glyph {gid} at {em} px/em: {error}") from error
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--jobs", type=int, default=4)
    args = parser.parse_args()
    ids = inventory()
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        jobs = [pool.submit(check_sheet, i//COLUMNS, ids[i:i+COLUMNS]) for i in range(0, len(ids), COLUMNS)]
        results = [row for job in jobs for row in job.result()]
    expected = {(gid, em) for gid in ids for em in (32,128)}
    if {(gid, em) for gid, em, *_ in results} != expected or len(expected) != len(results):
        raise ValueError("missing or duplicate glyph comparison")
    (OUT/"errors.json").write_text(json.dumps(results))
    failed = []
    for gid, em, alpha, color, bounds, local in sorted(results):
        if alpha > (2 if em == 128 else 5) or color > 2 or bounds > 1 or local > (8 if em == 128 else 12):
            failed.append((gid, em, alpha, color, bounds, local))
    for em in (32,128):
        subset = [r for r in results if r[1] == em]
        print(f"{em} px/em: {len(subset)} glyphs, worst mean alpha {max(r[2] for r in subset):.2f}, "
              f"RGB {max(r[3] for r in subset):.2f}, bounds {max(r[4] for r in subset)} px, worst local RGB {max(r[5] for r in subset)}")
    if failed:
        raise SystemExit(f"{len(failed)} comparisons failed (gid, em, alpha, RGB, bounds, local RGB): {failed[:12]}")


if __name__ == "__main__":
    main()
