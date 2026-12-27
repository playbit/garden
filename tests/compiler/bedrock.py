"""M14 Track C. Build with the compiler cell, then run without Garden."""
from pathlib import Path
import re
import statistics
import subprocess

import app
import test

DIR = test.BUILD / "bedrock"
LEAVES = [
    ("clone.g", "clone_rights 3 17 64"),
    ("lookup_index.g", "lookup_index 65537 128"),
    ("lookup_match.g", "lookup_match 1 1 0 1 1"),
]


def checked(source, call):
    # The existing checked-program exporter needs a root. Only function 2
    # reaches the object writer. The root is never emitted or linked.
    path = DIR / "input.g"
    path.write_text(source + "\nfn main = { let _ = " + call + " }\n")
    data = DIR / "input"
    subprocess.run([test.BUILD / "export", "--program", path, data], check=True)
    return data.read_bytes()


def compile_leaves(peer):
    target = (test.BUILD / "target.bin").read_bytes()
    wrong = checked("fn clone_rights k u64, h u64, r u64 -> int = 0", "clone_rights 3 17 64")
    test.request(peer, target, wrong, "wrong leaf signature", mode=14)
    overflow = checked("fn clone_rights k u32, h u64, r u64 -> int = int (r + 1)", "clone_rights 3 17 64")
    test.request(peer, target, overflow, "leaf can trap", mode=14)
    wrong = checked("fn lookup_index h u64, t u32 -> u64 = h", "lookup_index 1 1")
    test.request(peer, target, wrong, "wrong leaf signature", mode=14)
    for file, call in LEAVES:
        data = checked((Path("bedrock/test") / file).read_text(), call)
        obj = test.request(peer, target, data, mode=14)
        assert obj == test.request(peer, target, data, mode=14)
        path = DIR / (call.split()[0] + ".o")
        path.write_bytes(obj)
        assert not app.llvm("nm", "-u", path)


def instructions(elf, name):
    code = app.llvm("objdump", "-d", "--no-show-raw-insn", "--no-print-imm-hex",
                    "--disassemble-symbols=" + name, elf)
    lines = re.findall(r"^\s*[0-9a-f]+:\s+(.+)$", code, re.M)
    ops = [" ".join(line.split("//")[0].split()) for line in lines]
    assert ops and "ret" in ops, code
    return ops


def inspect(elf, name):
    # Recheck the linked functions independently of the encoder's frame
    # estimate. These leaves need at most the FP/LR record, no other data.
    ops = instructions(elf, name)
    assert not any(op.split()[0] in ("bl", "blr", "br", "brk", "svc", "udf") for op in ops), ops
    frame = [op for op in ops if "sp" in op or "[" in op or op == "ret"]
    size = 0
    if frame[0] != "ret":
        assert frame[:4] == ["sub sp, sp, #16", "str x29, [sp]", "str x30, [sp, #8]", "mov x29, sp"], ops
        size = 16
        frame = frame[4:]
    restore = ["ldr x29, [sp]", "ldr x30, [sp, #8]", "add sp, sp, #16"] if size else []
    assert frame == (restore + ["ret"]) * ops.count("ret"), ops
    print(name, len(ops) * 4, "code bytes,", size, "stack bytes")


def inspect_path(elf, reference, c_limit, shell, leaves):
    # Clang inlines the C helpers. The shell calls each G leaf in turn.
    # Only invariant failures can reach finish or cap.c's bug.
    usage = elf.with_suffix(".su").read_text()
    for name, limit, expected in ((reference, c_limit, []), (shell, 48, leaves)):
        ops = instructions(elf, name)
        match = re.search(rf":{name}\t(\d+)\tstatic$", usage, re.M)
        assert match and int(match[1]) <= limit, name
        assert not any(op.split()[0] in ("br", "blr") for op in ops)
        calls = [op.split("<")[-1].strip(">") for op in ops if op.startswith("bl ")]
        if name == shell:
            calls = [c for c in calls if c != "finish"]
        if elf.name == "clone_check":
            calls = [c for c in calls if c != "bug"]
        assert calls == expected, ops
        print(name, len(ops) * 4, "code bytes,", match[1], "stack bytes")
    for name in leaves:
        inspect(elf, name)


def compare(name):
    elf = DIR / name
    assert not app.llvm("nm", "-u", elf)
    assert not re.search(r"INTERP|DYNAMIC", app.llvm("readelf", "-l", elf))
    if name == "clone":
        inspect(elf, "c_clone_rights")
        inspect(elf, "g_clone_rights")
    elif name == "lookup":
        inspect_path(elf, "cap_lookup", 0, "shell_lookup", ["g_lookup_index", "g_lookup_match"])
    else:
        inspect_path(elf, "c_check", 16, "shell_check",
                     ["g_lookup_index", "g_lookup_match", "g_clone_rights"])
    log = subprocess.check_output(["_build/vzrun", "_build/linux/Image", elf.with_suffix(".cpio"),
                                   "console=hvc0 quiet", "512", "1", "timeout=30"],
                                  text=True, stderr=subprocess.STDOUT, timeout=45)
    print(log)
    assert name + " comparison passed" in log
    if name == "clone":
        assert "Space SNAPSHOT: 0 with bit 63: -6" in log
    hz, count = map(int, re.search(r"Hz (\d+) decisions (\d+)", log).groups())
    pairs = re.findall(r"ticks C G (\d+) (\d+)", log)
    assert len(pairs) == 10
    for name, times in zip("CG", zip(*pairs)):
        ns = [int(t) * 1e9 / hz / count for t in times]
        print(f"{name} ns/decision: {statistics.median(ns):.3f} ({min(ns):.3f}–{max(ns):.3f})")


def run():
    DIR.mkdir(parents=True, exist_ok=True)
    subprocess.run(["gmake", test.BUILD / "export", test.BUILD / "target.bin", "conform"], check=True)
    rows = Path("_build/clone.trace").read_text().splitlines()
    with (DIR / "clone.inc").open("w") as out:
        for line in rows:
            _, _, kind, held, request, allowed = map(int, line.split())
            print(f"{{ {kind}u, {held}u, {request}ULL, {allowed} }},", file=out)
    test.session(compile_leaves)
    subprocess.run(["gmake", "-f", "Makefile", "-f", "tests/compiler/bedrock.mk",
                    DIR / "clone.cpio", DIR / "lookup.cpio", DIR / "clone_check.cpio"], check=True)
    compare("clone")
    compare("lookup")
    compare("clone_check")


if __name__ == "__main__":
    run()
