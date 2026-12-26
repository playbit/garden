"""M14 Track C. Build with the compiler cell, then run without Garden."""
from pathlib import Path
import re
import statistics
import subprocess

import app
import test

DIR = test.BUILD / "bedrock"
SOURCE = Path("bedrock/test/clone.g")


def checked(source):
    # The existing checked-program exporter needs a root. Only function 2
    # reaches the object writer. The root is never emitted or linked.
    path = DIR / "input.g"
    path.write_text(source + "\nfn main = { let _ = clone_rights 3 17 64 }\n")
    data = DIR / "input"
    subprocess.run([test.BUILD / "export", "--program", path, data], check=True)
    return data.read_bytes()


def compile_leaf(peer):
    target = (test.BUILD / "target.bin").read_bytes()
    wrong = checked("fn clone_rights k u64, h u64, r u64 -> int = 0")
    test.request(peer, target, wrong, "wrong leaf signature", mode=14)
    overflow = checked("fn clone_rights k u32, h u64, r u64 -> int = int (r + 1)")
    test.request(peer, target, overflow, "leaf can trap", mode=14)
    data = checked(SOURCE.read_text())
    obj = test.request(peer, target, data, mode=14)
    assert obj == test.request(peer, target, data, mode=14)
    (DIR / "leaf.o").write_bytes(obj)


def inspect(elf, name):
    # Recheck the linked functions independently of the encoder's frame
    # estimate. These leaves need at most the FP/LR record, no other data.
    code = app.llvm("objdump", "-d", "--no-show-raw-insn", "--no-print-imm-hex",
                    "--disassemble-symbols=" + name, elf)
    lines = re.findall(r"^\s*[0-9a-f]+:\s+(.+)$", code, re.M)
    ops = [" ".join(line.split("//")[0].split()) for line in lines]
    assert ops and "ret" in ops, code
    assert not any(op.split()[0] in ("bl", "blr", "br", "brk", "svc", "udf") for op in ops), code
    frame = [op for op in ops if "sp" in op or "[" in op or op == "ret"]
    size = 0
    if frame[0] != "ret":
        assert frame[:4] == ["sub sp, sp, #16", "str x29, [sp]", "str x30, [sp, #8]", "mov x29, sp"], code
        size = 16
        frame = frame[4:]
    restore = ["ldr x29, [sp]", "ldr x30, [sp, #8]", "add sp, sp, #16"] if size else []
    assert frame == (restore + ["ret"]) * ops.count("ret"), code
    print(name, len(ops) * 4, "code bytes,", size, "stack bytes")


def run():
    DIR.mkdir(parents=True, exist_ok=True)
    subprocess.run(["gmake", test.BUILD / "export", test.BUILD / "target.bin", "conform"], check=True)
    rows = Path("_build/clone.trace").read_text().splitlines()
    with (DIR / "clone.inc").open("w") as out:
        for line in rows:
            _, _, kind, held, request, allowed = map(int, line.split())
            print(f"{{ {kind}u, {held}u, {request}ULL, {allowed} }},", file=out)
    test.session(compile_leaf)
    subprocess.run(["gmake", "-f", "Makefile", "-f", "tests/compiler/bedrock.mk",
                    DIR / "clone.cpio"], check=True)
    elf = DIR / "clone"
    assert not app.llvm("nm", "-u", DIR / "leaf.o")
    assert not app.llvm("nm", "-u", elf)
    assert not re.search(r"INTERP|DYNAMIC", app.llvm("readelf", "-l", elf))
    for name in ("c_clone_rights", "g_clone_rights"):
        inspect(elf, name)
    log = subprocess.check_output(["_build/vzrun", "_build/linux/Image", DIR / "clone.cpio",
                                   "console=hvc0 quiet", "512", "1", "timeout=30"],
                                  text=True, stderr=subprocess.STDOUT, timeout=45)
    print(log)
    assert "clone comparison passed" in log and "Space SNAPSHOT: 0 with bit 63: -6" in log
    hz, count = map(int, re.search(r"Hz (\d+) decisions (\d+)", log).groups())
    pairs = re.findall(r"ticks C G (\d+) (\d+)", log)
    assert len(pairs) == 10
    for name, times in zip("CG", zip(*pairs)):
        ns = [int(t) * 1e9 / hz / count for t in times]
        print(f"{name} ns/decision: {statistics.median(ns):.3f} ({min(ns):.3f}–{max(ns):.3f})")


if __name__ == "__main__":
    run()
