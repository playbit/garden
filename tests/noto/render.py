"""Run the page cells with a private Garden share and disk. Retain compact GPU captures."""
import argparse
import concurrent.futures
import json
import shutil
import re
import subprocess
import tempfile
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "_build"
OUT = BUILD / "noto"


def sheets(count):
    yield 0, count, 32, 16
    for first in range(0, count, 6):
        yield first, min(6, count-first), 128, 6


def render(number, page):
    cell = OUT / f"page-{number:02}"
    count = len(page["gids"])
    views = list(sheets(count))
    with tempfile.TemporaryDirectory(prefix="boot-", dir=cell) as tmp:
        share = Path(tmp)
        frames = share / "_build/frames"
        frames.mkdir(parents=True)
        for binary, name in ((cell / "cell.bin", "page.bin"), (BUILD / "apps/gpu.g.bin", "gpu.bin"),
                             (BUILD / "apps/init.bin", "init.bin")):
            shutil.copyfile(binary, share / name)
        disk = share / "scratch.img"
        with disk.open("wb") as f:
            f.truncate(256 << 20)
        line = (f"console=hvc0 share=garden driver_async_probe=virtio-pci compositor=0 gpu=1 "
                f"frames={len(views)} first=2 -- /garden/page.bin /garden/gpu.bin /garden/init.bin")
        cmd = [BUILD/"vzrun", BUILD/"linux/Image", BUILD/"initramfs.cpio", line, "2048", "4",
               f"share={share}", f"disk={disk}", "gpu=1"]
        with (cell/"guest.log").open("w") as log:
            subprocess.run(cmd, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=180)
        log = (cell/"guest.log").read_text(errors="replace")
        match = re.search(rf"noto: {count} base glyphs at 32 and 128 px/em, (\d+) pieces, (\d+) atlas bytes, (\d+) paint bytes, last frame (\d+)", log)
        if not match or "bedrock: cell 0: exit 0:" not in log or "bedrock: all cells exited" not in log:
            raise RuntimeError(f"page {number}: see {cell/'guest.log'}")
        for frame, (first, n, em, cols) in enumerate(views, 1):
            w = cols*em*25//16
            h = ((n+cols-1)//cols)*em*3//2
            with Image.open(frames/f"{frame}.png") as img:
                x, y = (img.width-w)//2, (img.height-h*3)//2
                img.crop((x, y, x+w, y+h*3)).save(cell/f"{em}-{first}.png", compress_level=1)
        print(f"page {number:02}: {count} glyphs at both sizes, {match[2]} atlas bytes", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pages", type=int, nargs="*")
    parser.add_argument("--jobs", type=int, default=2)
    args = parser.parse_args()
    pages = json.loads((OUT/"pages/index.json").read_text())["pages"]
    selected = args.pages or list(range(len(pages)))
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        pending = [pool.submit(render, i, pages[i]) for i in selected]
        for task in concurrent.futures.as_completed(pending):
            task.result()


if __name__ == "__main__":
    main()
