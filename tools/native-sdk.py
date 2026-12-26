"""Embed the ordered object bundle, bootstrap runtime and target in Source."""
from pathlib import Path
import struct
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


if __name__ == "__main__":
    sdk(Path(sys.argv[1]), sys.argv[2:] == ["reorder"])
