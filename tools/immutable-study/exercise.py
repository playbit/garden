"""Boot the same instrumented image with v3 or record storage on private disks."""
import os
from pathlib import Path
import re
import shutil
from statistics import median
import subprocess
import time

work = Path.cwd().parent
if not __debug__ or Path(".git").exists() or not work.name.startswith("garden-immutable."):
    raise SystemExit("Use run.sh")
b = Path("_build")
body = (b / "apps/fs.g.bin").read_bytes()
serial = 0
samples = {k: [] for k in "vmb"}


def boot(mode, op, disk):
    global serial
    serial += 1
    tag = f"{serial:02}-{mode}-{op}"
    print(tag, end=" ", flush=True)
    seed = op in "shpax"
    payload = "apps/fs.g.bin" if seed else "tests/hello.bin"
    # The first path carries the experiment selector. Only seed boots
    # contain the service bytes. No virtio-fs, network or compiler port.
    path = f"/{mode}-{op}"
    manifest = work / "image.list"
    image = work / "image.cpio"
    base = [row for row in (b / "loader.list").read_text().splitlines(True)
            if row.split()[1] in ("/dev", "/dev/console", "/proc", "/init", "/cell")]
    manifest.write_text("".join(base) + f"""dir /apps 0755 0 0
file /apps/init.bin _build/apps/init.bin 0444 0 0
file {path} _build/{payload} 0444 0 0
file /probe _build/tests/fs_map.g.bin 0444 0 0
""")
    with image.open("wb") as f:
        subprocess.run([b / "linux/gen_init_cpio", manifest], stdout=f, check=True)
    assert (body in image.read_bytes()) == seed
    line = "console=hvc0 driver_async_probe=virtio-pci "
    if op == "f":
        line += f"fsids={1000*serial}-{1000*serial+999} fs=0 fsclient=1 "
    line += f"first=2 -- {path} /probe /apps/init.bin"
    log = work / (tag + ".log")
    cut = op in "hpaut"
    with log.open("wb") as f:
        p = subprocess.Popen([b / "vzrun", b / "linux/Image", image, line, "2048", "4",
                              "disk=" + str(disk), "timeout=45"],
                             env=dict(os.environ, GARDEN_BUILD_PORT="0"), stdout=f,
                             stderr=subprocess.STDOUT)
        try:
            if cut:
                until = time.monotonic() + 40
                while p.poll() is None and time.monotonic() < until:
                    if b"study cut" in log.read_bytes():
                        p.kill()
                        break
                    time.sleep(.01)
            p.wait(timeout=55)
        finally:
            if p.poll() is None:
                p.kill()
                p.wait()
    text = log.read_text(errors="replace").replace("\r", "")
    assert p.returncode == (-9 if cut else 0), text[-2500:]
    marker = {"z": "study empty", "f": "fs_map: wrote 36174296 bytes",
              "s": "study installed", "x": "study installed",
              "d": "study rejected", "e": "study absent", "g": "study absent"}
    assert ("study cut" if cut else marker.get(op, "study released")) in text, text[-2500:]
    if not cut:
        assert re.search(r"cell \d+: exit 0:", text), text[-2500:]
    assert not re.search(r"FAILED|\bfault:|cc-service:", text), text[-2500:]
    meters = [tuple(map(int, m)) for m in re.findall(r"meter (\d+) (\d+) (\d+)", text)]
    if op == "f":
        assert "cell 1: exit 0" in text, text[-1800:]
        fill, hashed, copied = map(int, re.search(r"fill_ns (\d+) hash (\d+) copy (\d+)", text).groups())
        spawn = int(re.search(r"spawn_ns (\d+)", text)[1])
        shared = int(re.search(r"study-fs, \d+ bytes at \S+, (\d+) shared", text)[1])
        assert hashed == len(body) + (64 if mode == "b" else 0)
        assert copied == (2 * len(body) if mode == "v" else hashed)
        assert len(meters) >= 4, text[-2500:]
        samples[mode].append((fill, spawn))
        print("fill/spawn ns", fill, spawn, "hash/copy", hashed, copied,
              "shared", shared, "meters", meters[:3])
    elif op in "lurt":
        assert "study simultaneous holds " in text
        prefix = re.findall(r"study-(?:first|second), \d+ bytes at \S+, (\d+) shared", text)
        assert len(prefix) == 2 and prefix[0] == prefix[1], text[-2200:]
        print("shared", prefix, "meters", meters)
    else:
        print("cut" if cut else meters[-1])


def fresh():
    disk = work / f"{serial}-empty.img"
    with disk.open("xb") as f:
        f.truncate(256 << 20)
    return disk


def clone(mode):
    copy = work / "trial.img"
    shutil.copyfile(work / ("b.img" if mode == "b" else "v.img"), copy)
    return copy


boot("v", "z", fresh())
for mode in "vb":
    disk = fresh()
    boot(mode, "s", disk)
    disk.rename(work / (mode + ".img"))

for order in ("vmb", "mbv", "bvm", "bmv", "mvb", "vbm"):
    for mode in order:
        boot(mode, "f", clone(mode))

for mode in "vb":
    for sequence in ("le", "re", "uge", "te"):
        disk = clone(mode)
        for op in sequence:
            boot(mode, op, disk)
    for sequence in ("he", "pge", "af"):
        disk = fresh()
        for op in sequence:
            boot(mode, op, disk)

# Keep the v3 body readable when the identical private record coexists.
disk = clone("v")
boot("b", "s", disk)
boot("v", "f", disk)
disk = fresh()
boot("b", "x", disk)
boot("b", "d", disk)
for mode, runs in samples.items():
    for label, values in zip(("fill", "spawn"), zip(*runs[:6])):
        print(mode, label, "ns median", median(values), "range", min(values), max(values))
