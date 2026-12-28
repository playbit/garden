"""Build a disposable sys.fs with a local origin populated from supplied public files."""
import argparse
import hashlib
from pathlib import Path
import shlex
import struct
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
CHUNK = 2 << 20
TAIL = 1 << 16  # objects.c


def filled(image, origin):
    """The program with its zeroed array of objects.c in the file, holding origin.

    A compiled program is at most 4 MiB. The objects are more, so they go into
    the finished one. What precedes them stays at its address, and what the
    file now gives of .bss is zero as before. The Blob IDs and the program
    trailer end every binary (cell/sys.h), so the array holds a copy of them.
    """
    base = 0x40000000  # SYS_CELL_RAM_IPA
    size = 140  # struct sys_program
    if image[-size - 16:-size - 8] == b"GRNAS02\0":
        size += 16 + 32 * int.from_bytes(image[-size - 8:-size - 4], "little")
    marker = b"origin of blobs\0"
    assert image.count(marker) == 1 and size <= TAIL - 16
    start = int.from_bytes(image[image.index(marker) + 16:][:8], "little") - base
    assert start >= len(image)
    result = image + bytes(start - len(image)) + origin
    return result + bytes((len(image) - size - len(result)) % 16) + image[-size:]


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("out", type=Path)
    cli.add_argument("files", nargs="+", type=Path)
    cli.add_argument("--record", type=Path, default=ROOT / "_build/app.env")
    cli.add_argument("--whole", action="store_true", help="serve only the supplied files as whole v1 blobs")
    cli.add_argument("--reader", action="store_true", help="also build the cold/warm reader and missing-font GPU check")
    args = cli.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    source = out / "src"
    source.mkdir(exist_ok=True)
    for name in ("prelude.g", "sketch", "sketch.g", "sys", "sys.g", "std", "std.g"):
        p = source / name
        if not p.exists():
            p.symlink_to(ROOT / "src" / name)
    (source / "fixture.g").write_bytes((HERE / "origin.g").read_bytes())
    objects = {}

    def keep(data):
        key = hashlib.sha256(data).digest()
        objects[key] = data
        return key

    recipe = {}
    for line in args.record.read_text().splitlines():
        if line.startswith(("APP_", "SYSTEM_ASSETS=")) and "=" in line:
            key, value = line.split("=", 1)
            recipe[key] = shlex.split(shlex.split(value)[0])

    # The desktop can publish catalog blobs already retained at this origin.
    whole = args.files if args.whole else [ROOT / path for path in recipe["SYSTEM_ASSETS"]]
    ranges = [] if args.whole else args.files
    for path in whole:
        data = path.read_bytes()
        keep(struct.pack("<8sQqq32s", b"GRDNBLB1", len(data), 0, 0, keep(data)))

    descriptors = {bytes.fromhex(line.partition("#")[0].strip())
                   for line in (ROOT / "tools/system-ranges.txt").read_text().splitlines()
                   if line.partition("#")[0].strip()}
    for file in ranges:
        body = file.read_bytes()
        manifest = b"".join(keep(body[i:i + CHUNK]) for i in range(0, len(body), CHUNK))
        descriptor = struct.pack("<8sQqq32s", b"GRDNBLB2", len(body), 0, 0, keep(manifest))
        if descriptor not in descriptors:
            cli.error(f"{file}: descriptor is absent from tools/system-ranges.txt")
        print(f"{file}: {len(body)} bytes, range {keep(descriptor).hex()}")
    origin = b"".join(digest + struct.pack("<Q", len(data)) + data for digest, data in objects.items())

    def run(argv, **opts):
        subprocess.run(argv, cwd=ROOT, check=True, **opts)

    native = args.record.resolve().parent / "native"
    run([*recipe["APP_CC"], f"-DORIGIN_SIZE={len(origin)}", "-c", HERE / "objects.c", "-o", out / "objects.o"])
    run([sys.executable, "-B", "tools/native-sdk.py", "--wrap", "cell_record_read", native, out / "native", out / "objects.o"])
    programs = ["fixture.done=done.bin"]
    if args.reader:
        for name in ("reader", "fallback"):
            (source / (name + ".g")).write_bytes((HERE / (name + ".g")).read_bytes())
            programs.append(f"{name}.main={name}.bin")
    for inputs, roots in ((out / "native", ["fixture.main=fs.bin"]), (native, programs)):
        run([sys.executable, "-B", "tools/programs.py", "--build", out, "--inputs", inputs, "--tree", source, *roots])
    (out / "fs.g.bin").write_bytes(filled((out / "fs.bin").read_bytes(), origin))


if __name__ == "__main__":
    main()
