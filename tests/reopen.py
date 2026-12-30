"""Run two local Sketch displays on the Garden image after gmake full."""
import hashlib
import re
import subprocess
import tempfile
from pathlib import Path

from edr import png


def exercise(private, base=""):
    build = Path("_build")
    disk = private / "store.img"
    with disk.open("xb") as f:
        f.truncate(256 << 20)
    share = private / "share"
    frames = share / "_build/frames"
    frames.mkdir(parents=True)
    # Like tests/funded, name the GPU port directly. run.sh adds C init
    # for a role line. This line boots a G first cell and a private disk.
    line = ("console=hvc0 share=garden driver_async_probe=virtio-pci first=3 gpu=0 frames=32 "
            f"prog0={base}/apps/gpu.g.bin prog1={base}/tests/reopen/clip.g.bin "
            f"-- {base}/tests/reopen/owner.g.bin {base}/tests/reopen/worker.g.bin "
            f"{base}/tests/reopen/pad.g.bin {base}/tests/reopen.g.bin")
    run = subprocess.run([build / "vzrun", build / "linux/Image", build / "initramfs.cpio",
                          line, "2048", "4", f"share={share}", f"disk={disk}", "gpu=1", "timeout=60"],
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=90)
    print(run.stdout, flush=True)
    run.check_returncode()
    log = run.stdout
    assert "reopen: ok" in log and "cell 11: exit 0:" in log
    assert log.count(": fault:") == 2 and "FAILED" not in log
    bob = re.findall(r"reopen: Bob presented during outage [12] ([0-9a-f]{64})", log)
    assert len(bob) == 2 and bob[0] != bob[1]
    assert log.count("refused second writer") == 3
    assert log.count("reopen: clipboard intact") == 6
    assert log.count("reopen: Alice presented") == 1
    attempts = log.split("compositor: the display is 1280x800")[1:]
    assert len(attempts) == 3

    def shown(attempt):
        numbers = re.findall(r"bedrock: frame (\d+):", attempt)
        return png(frames / (numbers[-1] + ".png"))

    first, recovered, closed = map(shown, attempts)
    replay = shown(attempts[1].split("reopen: Alice presented")[0])
    # The notebook appears to the right, then alone at the origin.
    ink = first(100, 128)
    assert ink != first(225, 256) == (255, 255, 255)
    # Solid scene boxes and Sketch's texture can round blue differently
    # by one level. Compare each rendering path exactly across visits.
    box = first(700, 40)
    assert box == recovered(760, 40) == closed(220, 40)
    assert all(abs(a - b) <= 1 for a, b in zip(box, ink))
    assert first(760, 40) == closed(100, 128) == (0, 0, 0)
    assert recovered(100, 128) == ink and recovered(225, 256) not in (ink, (255, 255, 255))

    assert replay(344, 256) == (255, 255, 255) and recovered(344, 256) == recovered(225, 256)
    assert recovered(255, 128) == (255, 255, 255)
    # Compare every displayed pixel against Bob's independent readback.
    paper = bytearray()
    for y in range(512):
        for x in range(512):
            r, g, b = replay(x, y)
            paper.extend((b, g, r, 255))
    assert hashlib.sha256(paper).hexdigest() == bob[0]
    print("The reopened paper matches Bob's frame pixel for pixel. Close left only the notebook.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=Path("_build").resolve()) as tmp:
        exercise(Path(tmp))
