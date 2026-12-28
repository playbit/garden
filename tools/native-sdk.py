"""Embed the ordered object bundle, bootstrap runtime and target in Source.

python3 tools/native-sdk.py --wrap SYMBOL,... NATIVE OUT OBJECT...

makes OUT the target inputs of NATIVE, a build's native directory, for
tools/programs.py --inputs, with a test's OBJECTs in front of the runtime's
SYMBOLs as ld --wrap puts them: OBJECT defines __wrap_SYMBOL, which everything
outside SYMBOL's own object calls, and may call __real_SYMBOL.
"""
from pathlib import Path
import shutil
import struct
import subprocess
import sys


def sdk(directory, reorder):
    manifest = directory.parent / "linker"

    def read(name):
        return [Path(p).read_bytes() for p in (manifest / name).read_text().splitlines()]

    support = read("support")
    if reorder:
        support.reverse()
    files = read("objects") + [b""] + support
    (directory / "sdk").write_bytes(b"".join(struct.pack("<I", len(b)) + b for b in files))
    (directory / "sdk.S").write_text(f"""\
.section .rodata
.global sdk, sdk_end, page, page_end, target
sdk: .incbin "{directory}/sdk"
sdk_end:
page: .incbin "{manifest}/runtime.bin"
page_end:
target: .incbin "{directory.parent}/target.bin"
""")


def wrap(symbols, native, out, objects):
    record = (native.parent / "app.env").resolve()
    nm, objcopy = subprocess.check_output(["sh", "-ec", '. "$1"; echo "$APP_NM"; echo "$APP_OBJCOPY"', "sh", record],
                                          text=True).splitlines()
    for name in ("guest", "linker"):
        (out / name).mkdir(parents=True, exist_ok=True)
    for name in ("target.bin", "linker/runtime.bin", "linker/support"):
        shutil.copyfile(native / name, out / name)
    manifest = []
    missing = set(symbols)
    for path in (native / "linker/objects").read_text().splitlines():
        defined = subprocess.check_output([nm, "--defined-only", "--extern-only", "--format=just-symbols", path], text=True).split()
        real = [f"--redefine-sym={s}=__real_{s}" for s in symbols if s in defined]
        if real:
            missing.difference_update(defined)
            renamed = out / f"{len(manifest)}-{Path(path).name}"
            subprocess.run([objcopy, *real, path, renamed], check=True)
            path = renamed
        manifest.append(path)
    if missing:
        raise SystemExit(f"the runtime does not define {', '.join(sorted(missing))}")
    for path in objects:
        renamed = out / ("wrap-" + path.name)
        subprocess.run([objcopy, *(f"--redefine-sym=__wrap_{s}={s}" for s in symbols), path, renamed], check=True)
        manifest.append(renamed)
    (out / "linker/objects").write_text("".join(f"{path}\n" for path in manifest))
    sdk(out / "guest", False)


if __name__ == "__main__":
    if sys.argv[1] == "--wrap":
        native, out, *objects = map(Path, sys.argv[3:])
        wrap(sys.argv[2].split(","), native, out, objects)
    else:
        sdk(Path(sys.argv[1]), sys.argv[2:] == ["reorder"])
