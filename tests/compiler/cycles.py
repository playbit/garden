"""Measure the stock compiler test outputs on Apple silicon using Darwin time."""
import re
import statistics
import struct
import subprocess
from pathlib import Path

import arm64

BUILD = Path("_build/native")
STOCK = BUILD / "stock"


def fixture(level):
    target = (BUILD / "target.bin").read_bytes()
    _, base, _, header, _ = struct.unpack("<IIII18s", target)
    page = (STOCK / ("control.bin" if level == "C" else f"pass{level}.bin")).read_bytes()
    arm64.decode(page, target, control=level == "C")
    labels = {struct.unpack_from("<Q", page, 29 + i * 15)[0] - base: name
              for i, name in enumerate(("compare", "copy", "set"))}
    asm = [".text", ".p2align 4"]
    for i, (word,) in enumerate(struct.iter_unpack("<I", page[header:])):
        if i * 4 in labels:
            symbol = "_test_" + labels[i * 4]
            asm.extend([".globl " + symbol, symbol + ":"])
        asm.append(f".long 0x{word:08x}")
    exe = STOCK / f"bench{level}"
    exe.with_suffix(".s").write_text("\n".join(asm) + "\n")
    subprocess.run(["gmake", "-f", "Makefile", "-f", "tests/compiler/cycles.mk", exe], check=True)
    print("level", level, len(page) - header, "code bytes")
    return exe


def measure():
    binaries = [fixture(level) for level in ("C", 0, 1, 2, 3, 4)]
    over = []
    for op, name in enumerate(("memcmp", "memcpy", "memset")):
        for size in (16, 256, 4096):
            rows = [[] for _ in binaries]
            for n in range(11):
                # Reverse the order every round to alternate each pair.
                for i in range(len(rows)):
                    index = i if n % 2 else len(rows) - 1 - i
                    result = subprocess.run(["/usr/bin/time", "-l", binaries[index], str(size), str(op)],
                                            text=True, capture_output=True, check=True)
                    match = re.search(r"(\d+)\s+cycles elapsed", result.stderr)
                    if not match:
                        raise RuntimeError(result.stderr)
                    if n:
                        rows[index].append(int(match[1]) / (16 << 20))
            ratio = statistics.median(rows[-1]) / statistics.median(rows[0])
            if ratio > 1.10:
                over.append(f"{name} {size}")
            print(name, size, *(f"{statistics.median(t):.2f} ({min(t):.2f}–{max(t):.2f})" for t in rows),
                  f"pass 4 vs control {ratio - 1:+.2%}", flush=True)
    print("Above the proposed 10% budget:", ", ".join(over) or "none")


if __name__ == "__main__":
    measure()
