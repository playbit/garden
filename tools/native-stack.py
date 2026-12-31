"""Check the machine stack that a compiled program reserves for its runtime.

The compiler adds RUNTIME_STACK (src/sys/compiler/program.g) to the
frames it counts itself. Nothing guards the end of a coroutine's stack,
so the deepest call chain in the linked runtime must fit. Read frames
and calls from the objects, where inlining and tail calls are settled.
"""
from pathlib import Path
import functools
import re
import subprocess
import sys

# Every function that calls through a pointer, and what it can reach. An
# object's name before a dot picks one of several functions of a name.
# The compiler counts the compiled functions that the last five enter.
POINTERS = {
    "alloc_room": ["cell_space_prepare"],
    "kv_begin_write": ["cell_space_prepare"],
    "kv_compact": ["cell_space_prepare"],
    "kv_fork": ["cell_space_prepare"],
    "kv_root_drop": ["cell_space_prepare"],
    "kv_root_set": ["cell_space_prepare"],
    "kv_get_inline_snapshot": ["index_block", "mapped_block"],
    "open_view": ["cell_space_map_at", "cell_space_snapshot_at"],
    "startup": ["cell_space_map_at", "cell_space_snapshot_at"],
    "sync_take": ["replica.admit"],
    "app_select_wait": ["admissible"],
    "cell_selection_open": ["retained_binding"],
    "valid_value": [],  # persist.c describes objects without a check
    "app_call_child": [],
    "app_coro_begin": [],
    "app_private_scrub": [],
    "cell_scrub_call": [],
}

# The assembly that moves the stack pointer to another stack, or back.
MOVES = {"_start", "app_private_scrub", "app_switch", "cell_scrub_call"}


def limits():
    """How often a recursive function can be on one stack."""
    text = Path("lang/co.h").read_text()
    channels, frames = (int(re.search(rf"#define {name}\s+(\d+)u", text)[1])
                        for name in ("CO_CHANNELS_MAX", "CO_FRAMES_MAX"))
    return {
        # Dropping a channel's last reader drops the endpoints and tasks
        # queued in it, and dropping a finished task those in its result.
        # Each is live until then, so a chain visits it once.
        "retire_ends": channels,
        "app_local_drop": channels + frames,
        # A buffer without room falls back to a channel without a buffer.
        "app_fixed_channel": 2,
    }


class Function:
    def __init__(self, home, name):
        self.home = home
        self.name = name
        self.frame = 0
        self.calls = set()
        self.tails = set()
        self.pointer = False


def read(objdump, path):
    text = subprocess.run([objdump, "-dr", "--no-show-raw-insn", path],
                          check=True, capture_output=True, text=True).stdout
    functions, here, last = {}, None, ""
    home = Path(path).stem
    for line in text.splitlines():
        if start := re.match(r"[0-9a-f]+ <(.+)>:$", line):
            here = functions.setdefault(start[1], Function(home, start[1]))
            last = ""
        elif reloc := re.search(r"R_AARCH64_(CALL|JUMP|CONDBR|TSTBR)\d+\s+([\w.]+)", line):
            last = ""
            name = reloc[2].removeprefix(".text.")
            (here.calls if reloc[1] == "CALL" else here.tails).add(name)
        elif code := re.match(r"\s*[0-9a-f]+:\s+(\S+)\s*(.*)", line):
            op, args = code[1], code[2]
            assert not last.startswith("bl "), f"{here.name}: a call without a relocation"
            if op == "sub" and args.startswith("sp, sp, "):
                size = re.match(r"sp, sp, #(\w+)(, lsl #12)?", args)
                assert size, f"{here.name}: a frame of unknown size: {line.strip()}"
                here.frame += int(size[1], 0) << (12 if size[2] else 0)
            elif re.match(r"w?sp, ", args) and op not in ("add", "cmp"):
                assert here.name in MOVES, f"{here.name}: a frame of unknown size: {line.strip()}"
            elif push := re.search(r"\[sp, #-(\w+)\]!", args):
                here.frame += int(push[1], 0)
            elif op == "blr" or op == "br" and not last.startswith(f"add {args.split()[0]},"):
                here.pointer = True  # a switch adds to its table's base first
            last = f"{op} {args}"
    return functions


def deepest(objects):
    known = {}
    for functions in objects:
        for f in functions.values():
            known.setdefault(f.name, []).append(f)
    names = limits()

    def find(home, name):
        """An object's own function comes before another object's."""
        if "." in name:
            home, name = name.split(".")
        found = known.get(name, [])
        return [f for f in found if f.home == home] or found

    @functools.cache
    def depth(f, left):
        """The stack that a call of f needs, and its deepest chain."""
        if f.name in names:
            i = list(names).index(f.name)
            if not left[i]:
                return 0, ()
            left = left[:i] + (left[i] - 1,) + left[i + 1:]
        assert not f.pointer or f.name in POINTERS, f"{f.name}: name what its pointer calls reach"
        best = f.frame, ()
        # A tail call gives the frame back first.
        for called, frame in ((f.calls | set(POINTERS.get(f.name, [])), f.frame), (f.tails, 0)):
            for name in called:
                targets = find(f.home, name)
                assert targets or name == "cell_main", f"{f.name}: no code for {name}"
                for target in targets:
                    if target is f and not frame:
                        continue  # a loop
                    try:
                        size, chain = depth(target, left)
                    except RecursionError:
                        raise AssertionError(f"{f.name}: a recursion without a limit") from None
                    best = max(best, (frame + size, chain))
        return best[0], (f"{f.name} {f.frame}", *best[1])

    full = tuple(names.values())
    return max(depth(f, full) for found in known.values() for f in found)


def main(objdump, *paths):
    sys.setrecursionlimit(4000)
    source = Path("src/sys/compiler/program.g").read_text()
    reserve = int(re.search(r"^const RUNTIME_STACK int = (\d+) \* 1024$", source, re.M)[1]) * 1024
    size, chain = deepest([read(objdump, path) for path in paths])
    if size > reserve:
        sys.exit(f"native-stack: the runtime needs {size} bytes of stack, over RUNTIME_STACK "
                 f"({reserve}):\n  " + "\n  ".join(chain[:24]))
    print(size)


if __name__ == "__main__":
    main(*sys.argv[1:])
