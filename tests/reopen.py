"""Run two local Sketch displays on the Garden image after gmake."""
import hashlib
import re
import subprocess
from pathlib import Path

from edr import png


def main():
    build = Path("_build")
    (build / "frames").mkdir(exist_ok=True)
    # Like tests/funded, name the GPU port directly. run.sh adds C init
    # for a role line. This line boots a G first cell and a private disk.
    line = ("console=hvc0 share=garden driver_async_probe=virtio-pci first=3 gpu=0 frames=32 "
            "prog0=/garden/_build/apps/gpu.g.bin prog1=/garden/_build/tests/reopen/clip.g.bin "
            "-- /garden/_build/tests/reopen/owner.g.bin /garden/_build/tests/reopen/worker.g.bin "
            "/garden/_build/tests/reopen/pad.g.bin /garden/_build/tests/reopen.g.bin")
    run = subprocess.run([build / "vzrun", build / "linux/Image", build / "initramfs.cpio",
                          line, "2048", "4", f"share={Path.cwd()}", "disk=_build/store.img",
                          "incognito=1", "gpu=1", "timeout=60"],
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=90)
    print(run.stdout, flush=True)
    run.check_returncode()
    log = run.stdout
    assert "reopen: ok" in log and "cell 11: exit 0:" in log
    assert log.count("fault:") == 2 and "FAILED" not in log
    bob = re.findall(r"reopen: Bob presented during outage [12] ([0-9a-f]{64})", log)
    assert len(bob) == 2 and bob[0] != bob[1]
    assert log.count("refused second writer") == 3
    assert log.count("reopen: clipboard intact") == 6
    assert log.count("reopen: Alice presented") == 1
    attempts = log.split("compositor: the display is 1280x800")[1:]
    assert len(attempts) == 3

    def shown(attempt):
        frames = re.findall(r"bedrock: frame (\d+):", attempt)
        return png(build / "frames" / (frames[-1] + ".png"))

    first, recovered, closed = map(shown, attempts)
    replay = shown(attempts[1].split("reopen: Alice presented")[0])
    # The notebook appears to the right, then alone at the origin.
    ink = first(100, 128)
    assert ink != first(225, 256) == (255, 255, 255)
    assert first(700, 40) == recovered(760, 40) == closed(220, 40) == ink
    assert first(760, 40) != ink and closed(100, 128) == (0, 0, 0)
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
    main()
