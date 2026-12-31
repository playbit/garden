"""N6. Link a native app with cell support, and compare both G Hello paths."""
from pathlib import Path
import re
import subprocess

from arm64 import LLVM

BUILD = Path("_build/native")
MAKE = ["gmake", "-s", "-f", "Makefile", "-f", "tests/compiler/hello.mk"]


def link(obj, count=None, *, control=False):
    obj = Path(obj)
    args = [f"NATIVE_OBJ={obj}"]
    if control:
        args.append("NATIVE_CONTROL=1")
    if count is None:
        elf = obj.with_suffix(".elf")
        args.append("native-link")
    else:
        elf = BUILD / f"{count}.elf"
        args.extend(["native-count", f"COUNT_DIR={BUILD}", f"COUNT_NAME={count}"])
    subprocess.run(MAKE + args, check=True)
    report = elf.with_suffix(".map").read_text()
    objects = set(re.findall(r"(\S+\.o):\(", report))
    assert str(obj) in objects, objects
    assert (str(BUILD / "observe.o") in objects) == (count is not None), objects
    assert (str(BUILD / "stack.o") in objects) == (not control), objects
    if not control:
        assert not any(name.endswith(".g.o") for name in objects if name != str(obj)), objects
    print(elf.stem, "link", *sorted(objects), flush=True)
    return elf


def run(elf, fault=None, *, faults=0, status=0, limit=90):
    binary = elf.with_suffix(".bin")
    subprocess.run([LLVM / "llvm-objcopy", "-O", "binary", elf, binary], check=True)
    log = subprocess.check_output(["./run.sh", "incognito=1", f"timeout={limit + 30}", binary],
                                  stderr=subprocess.STDOUT, text=True, timeout=limit)
    if fault:
        assert "bedrock: cell 0: fault: " + fault in log and log.count(": fault:") == (faults or 1), log
    else:
        assert f"bedrock: cell 0: exit {status}:" in log and log.count(": fault:") == faults, log
    return log


HELLO = re.compile(
    r"^hello from cell\n"
    r"sync: 1000000 ops in (\d+) ms \(CLOCK says (\d+) ms\): (\d+) ns per round trip\n"
    r"batched: 1000000 ops in (\d+) ms \(CLOCK says (\d+) ms\): (\d+) ns per op\n"
    r"counter frequency: (\d+) Hz\n", re.M)
COUNTS = re.compile(r"^ring slots (\d+) bells (\d+) clocks (\d+) singles (\d+) batches (\d+)$", re.M)


def verify(elf, counted):
    log = run(elf)
    match = HELLO.search(log)
    assert match and log.count("hello from cell") == 1, log
    times = list(map(int, match.groups()))
    for i in (0, 3):
        elapsed, clock, ns = times[i:i + 3]
        # For a million operations integer ms and ns/op coincide. CLOCK
        # brackets the tick reads, allowing 1 ms for separate truncations.
        assert elapsed == ns and elapsed > 0 and clock + 1 >= elapsed, log
    assert times[-1] > 0, log
    print(elf.stem, match.group().strip(), flush=True)
    counts = COUNTS.findall(log)
    if not counted:
        assert not counts
        return times[-1]
    assert len(counts) == 1, log
    slots, bells, clocks, singles, batches = map(int, counts[0])
    # The four writes, four CLOCK calls and EXIT each take a slot and a bell.
    assert (slots, bells, clocks, singles, batches) == (2000009, 1001009, 4, 1000000, 1000), log
    print(elf.stem, "ring", slots, "slots", bells, "bells", singles, "singles", batches, "batches")
    return times[-1], counts[0]


def main():
    frame = BUILD / "select_frame.elf"
    subprocess.run(MAKE + [frame], check=True)
    log = run(frame)
    assert "select: frame delivered" in log, log
    obj = BUILD / "hello.o"
    plain = verify(link(obj), False)
    control = verify(link("_build/obj/tests/hello.g.o", "control", control=True), True)
    native = verify(link(obj, "counted"), True)
    assert native == control and native[0] == plain, (control, native, plain)


if __name__ == "__main__":
    main()
