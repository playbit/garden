"""Measure frequently changing GUI text and the cost of retaining COLRv1 vectors across VM boots."""
import argparse
import math
import re
import shutil
import statistics
import struct
import subprocess
import tempfile
import time
import uuid
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
BUILD = ROOT / "_build"
OUT = BUILD / "gui-text-perf"
MODES = {"inter": 0, "reuse": 1, "new": 2, "common": 3}
FIELDS = "hits misses prepare read write upload uploaded peak temporary readbytes written pages commit replaced scratch".split()


def revision(font):
    """Increase head.fontRevision by one unit, preserving sfnt table and whole-file checksums."""
    original = font.read_bytes()
    data = bytearray(original)
    word = struct.Struct(">I")

    def checksum(content):
        return sum(x for (x,) in word.iter_unpack(content + bytes(-len(content) % 4))) & 0xffffffff

    count, = struct.unpack_from(">H", data, 4)
    entry = next(i for i in range(12, 12+16*count, 16) if data[i:i+4] == b"head")
    head, size = struct.unpack_from(">II", data, entry+8)
    word.pack_into(data, head+4, word.unpack_from(data, head+4)[0]+1)
    word.pack_into(data, head+8, 0)
    word.pack_into(data, entry+4, checksum(data[head:head+size]))
    word.pack_into(data, head+8, (0xb1b0afba-checksum(data)) & 0xffffffff)
    assert checksum(data) == 0xb1b0afba and data != original
    changes = [f"  bytes[{i}] = {b}" for i, b in enumerate(data) if b != original[i]]
    return "fn apply bytes view byte = {\n" + "\n".join(changes) + "\n}\n"


def wrap(src, file, name, renamed, wrapper):
    path = src / file
    code = path.read_text()
    signature = "fn " + name + " "
    assert code.count(signature) == 1, path
    path.write_text(code.replace(signature, "fn "+renamed+" ") + "\n" + (HERE/wrapper).read_text())


def build():
    with tempfile.TemporaryDirectory(dir=OUT) as temp:
        src = Path(temp) / "src"
        shutil.copytree(ROOT/"src", src)
        app = src/"tests/colorperf"
        app.mkdir()
        shutil.copyfile(HERE.parent/"object.g", src/"tests/fontobject.g")
        for name in ("cache.g", "feed.g"):
            shutil.copyfile(HERE/name, app/name)
        (app/"revision.g").write_text(revision(BUILD/"noto/Noto-COLRv1.ttf"))
        wrap(src, "std/text/color/paint.g", "compile", "compilefont", "compile.g")
        wrap(src, "std/paint/emoji.g", "cached", "stockcached", "upload.g")
        noto = src/"std/text/noto.g"
        source, matches = re.subn(r"^fn name -> arr 32 byte = \{.*?^\}",
                                  "fn name -> arr 32 byte = tests.colorperf.feed.facename",
                                  noto.read_text(), flags=re.M | re.S)
        assert matches == 1
        noto.write_text(source)
        entries = {name: f"tests.colorperf.feed.main startup {mode} 80 false" for name, mode in MODES.items()}
        entries.update(first="tests.colorperf.feed.main startup 1 1 false", revised="tests.colorperf.feed.main startup 1 1 true",
                       hold="tests.colorperf.feed.hold = true\n  tests.colorperf.feed.main startup 1 1 false")
        entries["owner0"] = "sys.desktop.run startup\n  tests.colorperf.cache.finish 0"
        build_cells(src, app, entries)

        # Compile the from-font control before adding any persistent root.
        with (app/"cache.g").open("a") as code:
            code.write("\n" + (HERE/"store.g").read_text())
        wrap(src, "std/text/color/paint.g", "compile", "prepare", "restore.g")
        owners = {}
        for owner, version, inspect in (("owner1", 1, 0), ("owner2", 2, 0),
                                        ("mem1", 1, 1), ("mapped", 1, 2), ("fenced", 1, 3)):
            owners[owner] = (f"tests.colorperf.cache.format = {version}\n"
                             f"  tests.colorperf.cache.inspect = {inspect}\n"
                             "  sys.desktop.run startup\n"
                             "  tests.colorperf.cache.finish (tests.colorperf.cache.flush ())")
        build_cells(src, app, owners)


def build_cells(src, app, entries):
    for name, body in entries.items():
        param = "cap Mailbox" if "desktop.run" in body else "std.start.Grants"
        (app/f"{name}.g").write_text(f"fn main startup {param} = {{\n  {body}\n}}\n")
    for name in entries:
        output = OUT/name
        output.mkdir(exist_ok=True)
        with (output/"cell.c").open("wb") as file:
            subprocess.run([ROOT/"tools/build-app.sh", "--emit", BUILD/"lang", src,
                            f"tests.colorperf.{name}.main"], stdout=file, cwd=ROOT, check=True)
        subprocess.run([BUILD/"app-backend", "--direct", BUILD/"app.env",
                        output/"cell.c", output], cwd=ROOT, check=True)


def boot(share, label, client, version, owner=None, capture=False):
    owner = owner or f"owner{version}"
    compositor = BUILD/"apps/compositor.g.bin" if owner == "stock" else OUT/owner/"app.bin"
    for name, binary in (("owner", compositor), ("feed", OUT/client/"app.bin")):
        shutil.copyfile(binary, share/f"{name}.bin")
    disk = share/("pixels.img" if capture else "store.img")
    if not disk.exists():
        with disk.open("wb") as file:
            file.truncate(256 << 20)
    roles = "compositor=0 gpu=2"
    bins = "/garden/owner.bin /garden/feed.bin /garden/gpu.g.bin"
    options = []
    if client == "hold":
        instance = "paint-" + uuid.uuid4().hex[:8]
        roles += " gateway=3 service=0 fs=4 fsclient=5 first=6"
        bins += " /garden/gateway.g.bin"
        options.append(f"agent={BUILD}/{instance}.sock")
    else:
        roles += " fs=3 fsclient=4 first=5"
        if capture:
            roles += " frames=1"
    line = f"console=hvc0 share=garden driver_async_probe=virtio-pci {roles} -- {bins} /garden/origin.bin /garden/done.bin /garden/init.bin"
    path = OUT/f"{label}.log"
    command = [BUILD/"vzrun", BUILD/"linux/Image", BUILD/"initramfs.cpio", line, "2048", "4",
               f"share={share}", f"disk={disk}", "gpu=1", *options]
    with path.open("w") as log:
        if client == "hold":
            with subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT, cwd=ROOT) as guest:
                try:
                    deadline = time.monotonic()+30
                    ready = "resident payload open" if owner == "mapped" else "resident probe ready"
                    while ready not in path.read_text():
                        if guest.poll() is not None or time.monotonic() >= deadline:
                            raise RuntimeError(f"resident probe failed, see {path}")
                        time.sleep(.05)
                    subprocess.run([BUILD/"garden", "halt", "-n", instance], cwd=ROOT,
                                   stdout=subprocess.DEVNULL, check=True, timeout=10)
                    guest.wait(timeout=10)
                finally:
                    if guest.poll() is None:
                        guest.kill()
            console = path.read_text()
            assert "bedrock: halt" in console
            if owner == "mem1":
                assert "resident lookups 4 0\n" in console, path
            found = re.search(r"bedrock: pool: (\d+) KiB of the host's", console)
            assert found, path
            print(label, "live store pool KiB", found[1], flush=True)
            return
        subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, cwd=ROOT, timeout=150, check=True)
    console = path.read_text()
    frames = [list(map(int, row.split())) for row in re.findall(r"^frame ([\d ]+)$", console, re.M)]
    cache = re.findall(r"^cache ([\d ]+)$", console, re.M)
    if ("bedrock: all cells exited" not in console or "bedrock: cell 1: exit 0:" not in console
            or len(frames) != (80 if client in MODES else 1) or len(cache) != 1):
        raise RuntimeError(f"incomplete benchmark, see {path}")
    assert ("bedrock: frame 1:" in console) == capture, path
    counters = list(map(int, cache[0].split()))
    assert len(counters) == len(FIELDS), path
    assert [row[0] for row in frames] == list(range(len(frames))), path
    assert all(row[5] > 2000 for row in frames), path
    values = dict(zip(FIELDS, counters))
    if version == 0:
        assert not any(values[k] for k in ("write", "written", "pages", "commit")), (path, values)
    if owner == "fenced":
        waited = re.search(r"^waited for uploads (\d+) us$", console, re.M)
        assert waited, path
        values["fence"] = int(waited[1])
    print(label, "first/composite us", frames[0][3], values, flush=True)
    return frames, values


def measure(trials):
    warm = {mode: [] for mode in MODES}
    for trial in range(trials):
        with tempfile.TemporaryDirectory(dir=OUT) as temp:
            share = Path(temp)
            (share/"_build/frames").mkdir(parents=True)
            shutil.copyfile(OUT/"origin/fs.g.bin", share/"origin.bin")
            shutil.copyfile(OUT/"origin/done.bin", share/"done.bin")
            for role in ("gpu.g", "init", "gateway.g"):
                shutil.copyfile(BUILD/f"apps/{role}.bin", share/f"{role}.bin")
            modes = list(MODES)
            for mode in modes[trial % len(modes):] + modes[:trial % len(modes)]:
                frames, cache = boot(share, f"{trial}-{mode}", mode, 0)
                assert cache["hits"] == 0
                assert cache["misses"] == {"inter": 0, "reuse": 4, "new": 83, "common": 4}[mode], cache
                warm[mode].extend(frames[8:])
            for capture in (False, True):
                restart_series(share, trial, capture)
    for mode, rows in warm.items():
        for i, field in enumerate(("build", "client", "composite", "ack", "glyphs"), 1):
            values = sorted(r[i] for r in rows)
            print(mode, field, "median/p95/max", statistics.median(values),
                  values[math.ceil(len(values)*.95)-1], values[-1])


def restart_series(share, trial, capture):
    prefix = f"{trial}-pixels" if capture else str(trial)
    picture = share/"_build/frames/1.png"
    expected_pixels = None
    for label, client, version, hits, misses in (
            ("font", "first", 0, 0, 4), ("seed", "first", 1, 0, 4),
            ("restart", "first", 1, 4, 0), ("fenced", "first", 1, 4, 0),
            ("revision", "revised", 1, 0, 4), ("revised-hit", "revised", 1, 4, 0),
            ("version", "revised", 2, 0, 4), ("version-hit", "revised", 2, 4, 0)):
        picture.unlink(missing_ok=True)
        _, cache = boot(share, f"{prefix}-{label}", client, version,
                        "fenced" if label == "fenced" else None, capture)
        assert (cache["hits"], cache["misses"]) == (hits, misses), cache
        assert cache["uploaded"] > 0 and cache["readbytes"] + cache["written"] == (
            cache["uploaded"] if version else 0), cache
        if label == "fenced":
            assert cache["fence"] > 0
        if capture:
            pixels = picture.read_bytes()
            if expected_pixels is None:
                expected_pixels = pixels
            assert pixels == expected_pixels, (label, "first draw differs from the font")
        elif label == "restart":
            boot(share, f"{trial}-resident-stock", "hold", 0, "stock")
            boot(share, f"{trial}-resident-mapped", "hold", 1, "mem1")
            boot(share, f"{trial}-resident-open", "hold", 1, "mapped")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--trials", type=int, default=3)
    args = parser.parse_args()
    if args.trials < 1:
        parser.error("--trials must be positive")
    OUT.mkdir(parents=True, exist_ok=True)
    OUT = Path(tempfile.mkdtemp(prefix="run-", dir=OUT))
    print("Benchmark binaries and logs:", OUT, flush=True)
    subprocess.run(["python3", ROOT/"tests/installed-blobs/build.py", OUT/"origin",
                    BUILD/"noto/Noto-COLRv1.ttf"], check=True)
    build()
    measure(args.trials)
