"""Compare every original COLRv1 glyph ID against an independent full-face render."""
import argparse
import concurrent.futures
import json
import subprocess

from PIL import Image, ImageChops, ImageStat

from render import OUT, ROOT, sheets


def compare(images, expected, em):
    alpha = images[2].getchannel("R")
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
    differences = [ImageChops.difference(actual, ref) for actual, ref in zip(images[:2], expected[:2])]
    ce = max(max(ImageStat.Stat(diff, mask).mean) for diff in differences)
    # Average over 1/16 em squares. A small emblem or a digit can disappear
    # inside a much larger, otherwise correct area of color.
    local = max(hi for diff in differences for _, hi in diff.reduce(em//16).getextrema())
    return ae, ce, bounds, local


def check_page(number, page, font):
    folder = OUT / f"page-{number:02}"
    rows = []
    gids = page["gids"]
    for first, n, em, cols in sheets(len(gids)):
        w, h = em*25//16, em*3//2
        height = ((n+cols-1)//cols)*h
        with Image.open(folder / f"{em}-{first}.png") as frame:
            assert frame.size == (cols*w, 3*height)
            panel = frame.convert("RGB")
        batch = gids[first:first+n]
        raw = subprocess.check_output([OUT/"reference", font, str(em), *map(str, batch)])
        area = w*h
        assert len(raw) == n*area*7
        for slot, gid in enumerate(batch):
            x, y = slot%cols*w, slot//cols*h
            actual = [panel.crop((x,y+j*height,x+w,y+h+j*height)) for j in range(3)]
            data = raw[slot*area*7:(slot+1)*area*7]
            ref = [Image.frombytes("RGB", (w,h), data[:3*area]),
                   Image.frombytes("RGB", (w,h), data[3*area:6*area]),
                   Image.frombytes("L", (w,h), data[6*area:])]
            try:
                ae, ce, bounds, local = compare(actual, ref, em)
            except ValueError as error:
                raise ValueError(f"glyph {gid} at {em} px/em: {error}") from error
            rows.append((gid, em, ae, ce, bounds, local))
    (folder/"errors.json").write_text(json.dumps(rows))
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pages", type=int, nargs="*")
    parser.add_argument("--jobs", type=int, default=4)
    args = parser.parse_args()
    pages = json.loads((OUT/"pages/index.json").read_text())["pages"]
    selected = args.pages or list(range(len(pages)))
    results = []
    font = ROOT/"tools/ui-assets/colr/Noto-COLRv1.ttf"
    original = list(map(int, subprocess.check_output([OUT/"reference", font, "--list"]).split()))
    if len(original) != 4012 or original != [gid for page in pages for gid in page["gids"]]:
        raise ValueError("page index differs from the original COLRv1 base glyph list")
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        jobs = [pool.submit(check_page, i, pages[i], font) for i in selected]
        for task in concurrent.futures.as_completed(jobs):
            results.extend(task.result())
    expected = {(gid, em) for i in selected for gid in pages[i]["gids"] for em in (32,128)}
    if {(gid, em) for gid, em, *_ in results} != expected or len(expected) != len(results):
        raise ValueError("missing or duplicate glyph comparison")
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
