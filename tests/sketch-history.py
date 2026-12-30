#!/usr/bin/env python3
"""Restart Sketch's drawing coroutine on a private disk, through the page limit."""
from pathlib import Path
import selectors
import signal
import subprocess
import tempfile
import time

root = Path(__file__).resolve().parents[1]
build = root / "_build"
with tempfile.TemporaryDirectory(dir=build) as tmp:
    disk = Path(tmp) / "history.img"
    with disk.open("xb") as f:
        f.truncate(256 << 20)
    cmd = [build / "vzrun", build / "linux/Image", build / "initramfs.cpio",
           "console=hvc0 share=garden driver_async_probe=virtio-pci -- /garden/_build/tests/sketch_history.g.bin",
           "2048", "4", f"share={root}", f"disk={disk}"]
    sizes = [0, 256, 4096, 32768, 65280, 65536]
    for i, count in enumerate(sizes):
        log = subprocess.check_output(cmd, cwd=root, stderr=subprocess.STDOUT, timeout=60, text=True)
        assert "cell 0: exit 0:" in log and f"history: opened {count} in " in log, log[-3000:]
        if count == sizes[-1]:
            assert "history: full" in log
        else:
            goal = sizes[i + 1]
            live = goal + (goal < sizes[-1])
            assert f"history: committed {goal} live {live}" in log
        print("\n".join(line for line in log.splitlines() if line.startswith("history:")), flush=True)

    # Cut the VM at the final lift on another fresh disk. Scheduling can
    # land on either side of the sync. Replay checks every segment.
    cut = Path(tmp) / "cut.img"
    with cut.open("xb") as f:
        f.truncate(256 << 20)
    cmd[-1] = f"disk={cut}"
    with subprocess.Popen(cmd, cwd=root, stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as vm:
        try:
            last = b""
            deadline = time.monotonic() + 60
            with selectors.DefaultSelector() as ready:
                ready.register(vm.stdout, selectors.EVENT_READ)
                while b"history: lifting at 256" not in last:
                    assert ready.select(max(0, deadline - time.monotonic())), last
                    chunk = vm.stdout.read1(8192)
                    assert chunk, last
                    last = (last + chunk)[-8192:]
        finally:
            vm.kill()
            result = vm.wait(timeout=10)
        assert result == -signal.SIGKILL, last
    log = subprocess.check_output(cmd, cwd=root, stderr=subprocess.STDOUT, timeout=60, text=True)
    assert "cell 0: exit 0:" in log, log[-3000:]
    assert "history: opened 128 in " in log or "history: opened 256 in " in log, log[-3000:]
    print("Power cut", next(line for line in log.splitlines() if "history: opened" in line))
