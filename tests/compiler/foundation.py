"""N8.8. Rebuild and recover offline on a disposable Garden store."""
import argparse
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import tempfile

import entry
import linker
import snapshot
import source
import test

DIR = test.BUILD / "foundation"
FIXTURE = Path("tests/compiler/foundation")
SEED = DIR / "builder.bin"
OWNER = DIR / "owner.bin"
KERNEL = Path("_build/linux/Image")


def trace(path):
    data = path.read_bytes()
    print(path, len(data), source.digest(data).hex())
    return data


def prepare():
    tree = DIR / "src"
    if tree.exists():
        shutil.rmtree(tree)
    shutil.copytree("src", tree, ignore=shutil.ignore_patterns(".base"))
    for file in FIXTURE.glob("*.g"):
        shutil.copy(file, tree)
    subprocess.run([*source.MAKE, "-f", "tests/compiler/foundation.mk", "foundation"], check=True)
    profile = entry.inputs(test.BUILD)
    target, sdk, _ = profile
    objects = []
    for name in ("objects", "support"):
        if objects:
            objects.append(b"")
        for path in (test.BUILD / "linker" / name).read_text().splitlines():
            objects.append(trace(Path(path)))
    assert linker.bundle(objects) == sdk
    for file in (DIR / "objects").read_text().splitlines():
        trace(Path(file))
    for file in (KERNEL, Path("_build/bedrock"), Path("_build/cell-launcher"),
                 DIR / "builder.o", DIR / "owner.o", SEED, OWNER,
                 DIR / "refusal", DIR / "sequence", test.BUILD / "target.bin", test.BUILD / "linker/runtime.bin"):
        trace(file)

    root, data, _, _ = snapshot.runtime_fixture(test.STOCK)
    jobs = [
        entry.application(tree, "builder.main", profile),
        struct.pack("<I", 0xfffffff9) + root + data + target,
        entry.application(tree, "sys.bootstrap.main", profile),
        entry.application(tree, "system.main", profile),
        entry.application(tree, "broken.main", profile),
    ]
    files = []
    for i, job in enumerate(jobs):
        path = DIR / f"job{i}"
        path.write_bytes(job)
        trace(path)
        files.append(path)
    subprocess.run(["python3", "tools/system-assets.py", DIR / "assets", "/dev/null", *files], check=True)
    trace(DIR / "assets")
    lines = Path("_build/initramfs.list").read_text().splitlines()
    for mode in ("install", "trial", "failed", "recover", "sequence"):
        listing = DIR / (mode + ".list")
        rows = [r for r in lines if r.split()[1] in ("/cell", "/dev", "/dev/console", "/proc")]
        bedrock = Path("_build/bedrock")
        if mode == "failed":
            bedrock = DIR / "refusal"
        if mode == "sequence":
            bedrock = DIR / "sequence"
            rows.append(f"file /failed {DIR}/refusal 0755 0 0")
        rows += [f"file /init {bedrock} 0755 0 0", f"file /owner {OWNER} 0444 0 0"]
        if mode in ("install", "recover", "sequence"):
            rows.append(f"file /seed {SEED} 0444 0 0")
        if mode in ("install", "sequence"):
            rows.append(f"file /system-assets {DIR}/assets 0444 0 0")
        listing.write_text("\n".join(rows) + "\n")
        image = DIR / (mode + ".cpio")
        with image.open("wb") as out:
            subprocess.run(["_build/linux/gen_init_cpio", listing], stdout=out, check=True)
        trace(image)


def boot(disk, mode, programs=None):
    seed = mode in ("install", "recover", "sequence")
    if programs is None:
        programs = "first=1 -- /seed /owner" if seed else "first=0 -- /owner"
    result = subprocess.run(["_build/vzrun", KERNEL, DIR / (mode + ".cpio"),
                             "console=hvc0 driver_async_probe=virtio-pci " + programs,
                             "2048", "4", "disk=" + str(disk)],
                            env=dict(os.environ, GARDEN_BUILD_PORT="0"),
                            text=True, capture_output=True, timeout=180)
    log = result.stdout + result.stderr
    print(mode, log, flush=True)
    assert result.returncode == 0
    return log


def check(boots):
    install, trial, failed, rejected, recovery = boots
    for log in boots:
        assert "cc-service:" not in log and ": fault:" not in log
    assert "trial failure before first cell" in failed and "bedrock: cell " not in failed
    assert "local compiler failed before returning bytes" in rejected and "local ready" not in rejected
    assert "exit 42:" in rejected
    for visit, log in enumerate((install, trial, recovery), 1):
        version = "before" if visit == 1 else "edited"
        assert f"system: {version} visit {visit}\n" in log and f"local ready {visit}\n" in log
        assert "cell 11: exit 0:" in log
    results = [re.findall(r"local (\w+) (\d+) ([0-9a-f]{64})", log) for log in boots]
    first, changed, early, refusal, restored = results
    assert not early and not refusal
    assert [r[0] for r in first] == ["compiler", "runtime", "bootstrap", "system"]
    assert [r[0] for r in changed] == ["compiler", "runtime", "bootstrap", "system", "broken"]
    assert first[:-1] == changed[:-2] and first[-1][2] != changed[-2][2]
    assert changed[:-1] == restored
    # Only installation and recovery may launch the host-built seed.
    launches = [re.findall(r"bedrock: cell \d+: compiler, (\d+) bytes", log) for log in boots]
    compiler = first[0][1]
    seeded = [str(SEED.stat().st_size)] + [compiler] * 3
    assert launches == [seeded, [compiler] * 5, [], [changed[-1][1]], seeded], launches
    return results


def sequence(log):
    # The Pi console multiplexes kernel messages with Bedrock writes.
    assert "Kernel panic" not in log
    log = re.sub(r"\[\s*\d+\.\d+\] [^\n]*\n", "", log)
    ids = re.findall(r"bedrock: this is Bedrock ([0-9a-f]{64}), ", log)
    good = source.digest((DIR / "sequence").read_bytes()).hex()
    bad = source.digest((DIR / "refusal").read_bytes()).hex()
    assert good != bad and ids == [good, good, bad, good, good], ids
    return check(log.split("bedrock: this is Bedrock ")[1:])


def run():
    with tempfile.TemporaryDirectory(dir=DIR) as tmp:
        disk = Path(tmp) / "disk.img"
        with disk.open("xb") as f:
            f.truncate(256 << 20)
        # With both failures installed, replay the trial under working
        # Bedrock to observe the compiler failure independently.
        results = check([boot(disk, mode) for mode in ("install", "trial", "failed", "trial", "recover")])
        other = Path(tmp) / "restarts.img"
        with other.open("xb") as f:
            f.truncate(256 << 20)
        restarted = sequence(boot(other, "sequence"))
        assert restarted == results
        return results


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", type=Path, help="check a Pi console from the same build against the VM")
    args = parser.parse_args()
    if args.serial:
        actual = sequence(args.serial.read_text(errors="replace"))
        expected = run()
        assert actual == expected
    else:
        prepare()
        run()
    print("Rebuilt the compiler, runtime, bootstrap and edited system after both failures")
