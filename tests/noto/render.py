"""Draw the installed Noto face with Garden's runtime painter in a private VM."""
import hashlib
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "_build"
OUT = BUILD / "noto"
FONT = OUT / "Noto-COLRv1.ttf"
COLUMNS = 6


def inventory():
    if hashlib.sha256(FONT.read_bytes()).hexdigest() != "b8e25ea68db82f9e4d0aee921f4420be2be39887bd5c893a2ad98710531f9d0c":
        raise ValueError("unexpected Noto font version")
    ids = list(map(int, subprocess.check_output([OUT/"reference", FONT, "--list"]).split()))
    if ids != list(range(13, 4025)):
        raise ValueError("HarfBuzz base glyphs differ from Garden's Noto range")
    return ids


def main():
    ids = inventory()
    count = (len(ids) + COLUMNS - 1) // COLUMNS
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        share = Path(tmp)
        frames = share / "_build/frames"
        frames.mkdir(parents=True)
        for binary in (OUT/"app.bin", BUILD/"apps/gpu.g.bin", OUT/"origin/fs.g.bin",
                       OUT/"origin/done.bin", BUILD/"apps/init.bin"):
            shutil.copyfile(binary, share / binary.name)
        disk = share / "scratch.img"
        with disk.open("wb") as f:
            f.truncate(256 << 20)
        line = (f"console=hvc0 share=garden driver_async_probe=virtio-pci compositor=0 gpu=1 "
                f"fs=2 fsclient=3 frames={count} first=4 -- /garden/app.bin /garden/gpu.g.bin "
                "/garden/fs.g.bin /garden/done.bin /garden/init.bin")
        cmd = [BUILD/"vzrun", BUILD/"linux/Image", BUILD/"initramfs.cpio", line, "2048", "4",
               f"share={share}", f"disk={disk}", "gpu=1"]
        log = OUT / "guest.log"
        with log.open("w") as stream:
            subprocess.run(cmd, stdout=stream, stderr=subprocess.STDOUT, check=True, timeout=900)
        console = log.read_text(errors="replace")
        summary = f"noto: {len(ids)} glyphs at 128 and 32 px/em, {len(ids)} preparations, {len(ids)} uploads"
        # The runner also returns zero on deadlock. Init can end the run
        # while the font service is still live, or be the last cell to exit.
        init = re.search(r"bedrock: cell (\d+) is init:", console)
        ended = "bedrock: init ended: the run ends" in console or "bedrock: all cells exited" in console
        if not init or not ended or f"bedrock: cell {init[1]}: exit 0:" not in console:
            raise RuntimeError(f"incomplete Noto shutdown, see {log}")
        if summary not in console or "bedrock: cell 0: exit 0:" not in console:
            raise RuntimeError(f"incomplete Noto run, see {log}")
        sheets = OUT / "sheets"
        sheets.mkdir(exist_ok=True)
        for i in range(count):
            with Image.open(frames/f"{i+1}.png") as img:
                assert img.size == (1280, 800)
                img.crop((0, 0, 1200, 720)).save(sheets/f"{i}.png", compress_level=1)
        print(summary)


if __name__ == "__main__":
    main()
