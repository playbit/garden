"""N5. Link a relocatable object from G against the normal cell support."""
from pathlib import Path
import re
import struct
import subprocess
import tempfile

from arm64 import LLVM

BUILD = Path("_build/native")
SOURCE = Path("tests/compiler/abi.g")


def fixtures():
    source = SOURCE.read_text()
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "abi.g"

        def export(program, error=None):
            path.write_text(program)
            run = subprocess.run([BUILD / "export", "--app", directory, BUILD / "app.in"],
                                 text=True, capture_output=True)
            data = (BUILD / "app.in").read_bytes()
            if error:
                assert run.returncode == 1 and error in run.stderr and not data, run
            else:
                assert run.returncode == 0 and data, run
            return data

        foreign = next(line for line in source.splitlines() if line.startswith("fn foreign "))
        export(source.replace(foreign, ""), "expected function abi.foreign")
        export(source.replace(foreign, foreign.replace("a + b", "a * b")), "unsupported")
        export(source.replace("tag i32", "tag byte"), "wrong ABI")
        export(source.replace("hello", "123456789"), "unsupported")
        return export(source)


def llvm(tool, *args):
    return subprocess.check_output([LLVM / ("llvm-" + tool), *args], text=True)


def relocations(obj):
    calls, pages, adds = {}, {}, {}
    for line in llvm("readelf", "-r", obj).splitlines():
        if "R_AARCH64_" in line:
            offset, _, kind, _, name, sign, addend = line.split()
            pc = int(offset, 16)
            if kind == "R_AARCH64_CALL26":
                assert (sign, addend) == ("+", "0") and pc not in calls
                calls[pc] = name
            else:
                assert (name, sign) == (".text", "+")
                if kind == "R_AARCH64_ADR_PREL_PG_HI21":
                    pages[pc] = addend
                else:
                    assert kind == "R_AARCH64_ADD_ABS_LO12_NC"
                    adds[pc - 4] = addend
    assert pages and pages == adds
    assert set(calls.values()) == {"app_write", "app_exit", "app_overflow", "abi_foreign"}
    assert list(calls.values()).count("abi_foreign") == 2
    return calls


def verify(elf, calls):
    symbols = {}
    for line in llvm("nm", "-P", "-S", "--defined-only", elf).splitlines():
        name, _, addr, size = line.split()
        symbols[name] = int(addr, 16), int(size, 16)
    report = elf.with_suffix(".map").read_text()
    base, = re.findall(r"^\s*([\da-f]+).*?/app\.o:\(\.text\)$", report, re.M)
    code = llvm("objdump", "-d", "--no-show-raw-insn", elf)
    insns = {int(addr, 16): asm.split() for addr, asm in
             re.findall(r"^\s*([\da-f]+):[ \t]+(.+)$", code, re.M)}
    start, size = symbols["abi_rotate"]
    moves = [ins for pc, ins in insns.items() if start <= pc < start + size and ins[0] == "mov"]
    assert any(ins[1] == "x16," for ins in moves) and any(ins[2] == "x16" for ins in moves), moves
    traps = {}
    for offset, name in calls.items():
        pc = int(base, 16) + offset
        target, _ = symbols[name]
        # LLD can silently insert a veneer. The native subset promises
        # direct calls only, so validate the original symbol's distance.
        delta = target - pc
        if delta % 4 or not -(1 << 27) <= delta < (1 << 27):
            raise OverflowError(name)
        assert insns[pc][0] == "bl" and int(insns[pc][1], 16) == target
        if name == "app_overflow":
            for fn in ("sum", "discard"):
                start, size = symbols["abi_" + fn]
                if start <= pc < start + size:
                    assert fn not in traps and pc + 4 < start + size
                    assert insns[pc + 4][:2] == ["brk", "#0"]
                    traps[fn] = pc + 4
    assert set(traps) == {"sum", "discard"}
    objects = sorted(set(re.findall(r"(\S+\.o):\(", report)))
    print(elf.stem, "link", *objects, flush=True)
    return traps


def run(elf):
    binary = elf.with_suffix(".bin")
    llvm("objcopy", "-O", "binary", elf, binary)
    log = subprocess.check_output(["./run.sh", "incognito=1", binary], stderr=subprocess.STDOUT,
                                  text=True, timeout=90)
    assert "bedrock: cell 0: exit 0:" in log, log[-3000:]
    return log


def main():
    directory = BUILD / "app"
    obj = BUILD / "app.o"
    calls = relocations(obj)
    subprocess.run(["gmake", "-s", "-f", "Makefile", "-f", "tests/compiler/app.mk",
                    "native-app", f"NATIVE_APP={obj}", f"APP_DIR={directory}"], check=True)
    try:
        verify(directory / "far.elf", calls)
    except OverflowError as error:
        assert str(error) == "app_overflow", error
    else:
        raise AssertionError("accepted an out-of-range relocation")
    text = directory / "main.elf"
    abi = directory / "checked.elf"
    verify(text, calls)
    traps = verify(abi, calls)
    hello = run(text)
    assert "\nhello\n" in hello and ": fault:" not in hello
    sites = {}
    for op, site, number, _, _ in struct.iter_unpack("<HHHHQ", (BUILD / "app.in").read_bytes()[8:]):
        if op == 1:
            fn = number
        if op == 9 and fn in (4, 5):
            sites[fn] = site
    assert sites == {4: 1, 5: 2}
    log = run(abi)
    expected = [(limit, name, str(sites[i]), traps[name])
                for i, name in enumerate(("sum", "discard"), 4) for limit in ("max", "min")]
    actual = [(limit, name, site, int(pc, 16)) for limit, name, site, pc in re.findall(
        r"(max|min) (sum|discard) overflow at line (\d+)\n"
        r"bedrock: cell \d+: fault: BRK instruction\n  esr=\w+ elr=(0x[\da-f]+)", log)]
    assert actual == expected and log.count(": fault:") == 4 and "\nnative calls passed\n" in log, (
        actual, expected, log[-3000:])
    print("native main, mixed calls, rotate, relocation range and overflow PCs passed", actual)


if __name__ == "__main__":
    main()
