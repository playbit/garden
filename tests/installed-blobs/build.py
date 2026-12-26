"""Build a disposable sys.fs with a local origin populated from supplied public files."""
import argparse
import hashlib
from pathlib import Path
import shlex
import struct
import subprocess

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
CHUNK = 2 << 20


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
    for name in ("prelude.g", "sys", "sys.g", "std", "std.g"):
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
    with (out / "objects").open("wb") as stream:
        for digest, data in objects.items():
            stream.write(digest + struct.pack("<Q", len(data)) + data)
    (out / "origin.S").write_text('.section .rodata\n.global origin_start, origin_end\n'
                                  '.balign 16\norigin_start:\n.incbin "objects"\norigin_end:\n')

    def run(argv, **opts):
        subprocess.run(argv, cwd=ROOT, check=True, **opts)

    with (out / "fs.c").open("wb") as compiled:
        run([ROOT / "_build/lang", "build", source, "fixture.main"], stdout=compiled)
    entries = [("done", "fixture.done")]
    if args.reader:
        (source / "reader.g").write_bytes((HERE / "reader.g").read_bytes())
        entries.append(("reader", "reader.main"))
        (source / "fallback.g").write_bytes((HERE / "fallback.g").read_bytes())
        entries.append(("fallback", "fallback.main"))
    for name, entry in entries:
        with (out / f"{name}.c").open("wb") as compiled:
            run([ROOT / "_build/lang", "build", source, entry], stdout=compiled)
        run([*recipe["APP_CC"], "-c", out / f"{name}.c", "-o", out / f"{name}.o"])
        run([*recipe["APP_LD"], *recipe["APP_OBJS"], out / f"{name}.o", "-o", out / f"{name}.elf"])
        run([*recipe["APP_OBJCOPY"], "-O", "binary", out / f"{name}.elf", out / f"{name}.bin"])
    for src, obj in ((out / "fs.c", "fs.o"), (HERE / "objects.c", "objects.o")):
        run([*recipe["APP_CC"], "-c", src, "-o", out / obj])
    run([*recipe["APP_CC"], "-I", out, "-c", out / "origin.S", "-o", out / "origin.o"])
    run([*recipe["APP_LD"], "-Wl,--wrap=cell_record_read", *recipe["APP_OBJS"],
         out / "fs.o", out / "objects.o", out / "origin.o", "-o", out / "fs.elf"])
    run([*recipe["APP_OBJCOPY"], "-O", "binary", out / "fs.elf", out / "fs.g.bin"])


if __name__ == "__main__":
    main()
