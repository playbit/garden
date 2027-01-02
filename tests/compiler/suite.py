"""Compare checked language fixtures and Garden programs with the native path.

Each exported program must compile and link. For a runnable program build a
separate C control only after the native link succeeds. An unsupported case
never gets a substitute executable. Keep a per-case report in the build tree.
"""
from collections import Counter
from dataclasses import dataclass
from itertools import chain
import json
from pathlib import Path
import re
import struct
import subprocess
import tempfile

import catalog
import hello
import models

OUT = hello.BUILD / "suite"
LANG = Path("lang/test")
EXPORT = hello.BUILD / "export"
# Programs that native G builds from source and not from a checked stream.
# The stream starts a record's stack over when the whole record is assigned,
# so keep_slices loses what it borrowed. The exporter refuses a coroutine that
# returns a buffer, as in await_bench and await_results, or any number but an
# int, as in await_numbers. build_early_results has such a coroutine too.
# It also refuses the buffers of build_init_values and build_slice_elements
# and the tasks that build_task_message, mixed_drop and release_order send.
# entry.py runs all but await_bench.
SOURCE_ONLY = {"lang.build_early_results", "lang.build_init_values", "lang.build_slice_elements",
               "lang.build_task_message", "src.tests.keep_slices.main", "src.tests.await_bench.main",
               "src.tests.await_numbers.main", "src.tests.await_results.main",
               "tasks.mixed_drop", "tasks.release_order"}
FAULT = "(a fault record)"
PANIC = "bedrock: cell 0: fault: BRK instruction, with elr inside main"
WRITE_FAULT = "bedrock: cell 0: fault ..."


@dataclass
class Case:
    name: str
    args: tuple
    output: tuple = ()
    error: str = ""
    code: int = 0
    check_only: bool = False
    report: str = ""


def markers(path, key):
    return tuple(re.findall(r"^-- " + key + r": (.*)$", path.read_text(), re.M))


def language():
    for path in sorted(LANG.glob("*.g")):
        want = markers(path, "expect")
        if not want:  # formatting only
            assert markers(path, "fmt"), path
            continue
        if want in (("ok",), ("same",)):
            want = markers(path, "build")
        only = markers(path, "only")
        yield Case("lang." + path.stem, (path, *only), markers(path, "run"),
                   "".join(line + "\n" for line in want), int(bool(want)), bool(only))

    # Tree checks include the exact stack/definition reports. Negative
    # assets commands exercise the same root checks as program builds.
    for path in sorted(LANG.glob("*/expect")):
        for block in re.split(r"^\$ ", path.read_text(), flags=re.M)[1:]:
            lines = block.splitlines(keepends=True)
            cmd, *root = lines[0].split()
            if cmd not in ("check", "build", "cc", "assets"):
                continue
            code = int(lines[1].split()[1]) if len(lines) > 1 and lines[1].startswith("= ") else 0
            if cmd == "assets" and not code:
                continue
            name = ".".join(["tree", path.parent.name, cmd, *root])
            text = "".join(lines[2:])
            yield Case(name, (path.parent, *root), code=code, check_only=cmd == "check",
                       error=text if code else "", report="" if code else text)


def programs():
    yield Case("src.tests.compiler.job.worker", ("src", "tests.compiler.job.worker"))
    yield Case("src.tests.entry.worker", ("src", "tests.entry.worker"))
    mains = subprocess.check_output(["_build/lang", "mains", "src"], text=True)
    for main in mains.splitlines():
        path = Path("src", *main.split(".")[:-1]).with_suffix(".g")
        yield Case("src." + main, ("src", main), markers(path, "run"))


def model_cases():
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        tree = models.prepare(Path(tmp), OUT)
        for main in models.MAINS:
            yield Case("model." + main, (tree, main), markers(Path("src/tests") / (main.split(".")[1] + ".g"), "run"))


def scalars():
    path = Path("tests/compiler/scalars.g")
    yield Case("scalar.widths", (path,), markers(path, "run"))
    # Keep the first failure in a discarded value, ahead of an observable
    # write and a second trap. Use parameters to exercise dynamic checks.
    traps = [
        ("add", "i8", "127", "x + 1", "overflow"),
        ("sub", "byte", "0", "x - 1", "overflow"),
        ("mul", "i16", "256", "x * x", "overflow"),
        ("mul64", "u64", "4294967296", "x * x", "overflow"),
        ("neg", "i32", "(-2147483648)", "-x", "overflow"),
        ("quot", "int", "(-9223372036854775808)", "x / -1", "overflow"),
        ("rem", "i8", "(-128)", "x % -1", "overflow"),
        ("zero", "u32", "0", "1 / x", "division by zero"),
        ("shift", "u16", "16", "1 << x", "shift by the width or more"),
        ("narrow", "int", "128", "i8 x", "i8 out of range"),
        ("negative", "int", "(-1)", "u64 x", "u64 out of range"),
        ("wide", "u64", "9223372036854775808", "int x", "int out of range"),
    ]
    for name, ty, value, expr, msg in traps:
        path = OUT / f"scalar.{name}.g"
        path.write_text(f'''fn trap x {ty} = {{
  write "before\\n"
  let _ = {expr}
  write "after\\n"
  assert false
}}
fn main = {{ trap {value} }}
''')
        yield Case("scalar." + name, (path,), ("before", "trap:2 " + msg, FAULT))


def tasks():
    for name in ("child", "words", "owner_trim", "task_arrays", "task_move", "task_frames", "task_owners", "task_tuples", "scrub_task", "messages", "single", "link_arg", "child_args", "kept_channels", "followed_channels", "narrowed_handles", "global_record", "global_record_init", "held_arrays", "startup_tasks", "receivers", "cap_select"):
        path = Path(f"tests/compiler/{name}.g")
        yield Case("tasks." + name, (path,), markers(path, "run"))
    # What the compiler reserves for a coroutine's machine stack.
    for name in ("mixed_drop", "nested_drop", "release_order", "stack_sizes"):
        path = Path(f"tests/compiler/{name}.g")
        yield Case("tasks." + name, (path,), markers(path, "run"))
    path = Path("tests/compiler/choices.g")
    yield Case("tasks.choices", (path,), markers(path, "run"))
    path = Path("tests/compiler/tasks.g")
    yield Case("tasks.fifo", (path,), markers(path, "run"))


def memory():
    for name in ("memory", "releases", "moves", "records", "held_references", "followed_links"):
        path = Path(f"tests/compiler/{name}.g")
        yield Case("memory." + name, (path,), markers(path, "run"))
    for name, code, error in [
        ("create", "let _ = try memcreate 4097", "1 memcreate failed"),
        ("map", "let m = try memcreate 4096; let _ = try map arr 3 byte m", "2 map failed"),
    ]:
        path = OUT / f"memory.{name}.g"
        path.write_text(f"fn main = {{ {code} }}\n")
        yield Case("memory." + name, (path,), ("main:" + error, FAULT))


def byte_ops():
    path = Path("tests/compiler/atomics.g")
    yield Case("bytes.atomics", (path,), markers(path, "run"))
    for root, trap in [("bad_blit", "2 std.blit: different lengths"),
                       ("bad_aes", "1 std.crypto.aes: invalid schedule or block size")]:
        yield Case("bytes." + root, ("src", "tests.compiler.bytes." + root), (root + ":" + trap, FAULT))
    # Test a too-short input, a negative offset and a huge offset. The
    # bounds failure takes precedence when the atomic is also misaligned.
    for name, expr, msg in [
        ("read", "let _ = load int data 0", "load"),
        ("negative", "store data (-1) (byte 0)", "store"),
        ("overflow", "store data 9223372036854775807 (u32 1)", "store"),
        ("precedence", "let _ = std.atomic.load u32 data 1", "std.atomic.load"),
    ]:
        path = OUT / f"bytes.{name}.g"
        path.write_text(f"fn main = {{ var data = arr 4 byte; {expr} }}\n")
        yield Case("bytes." + name, (path,), (f"main:2 {msg} out of bounds", FAULT))


def floats():
    path = Path("tests/compiler/floats.g")
    yield Case("float.values", (path,), markers(path, "run"))
    # The range check is on the truncated value. No numeric class can
    # silently take a hardware saturating or NaN-to-zero conversion.
    for name, ty, value, dst in [
        ("nan", "float", "(0.0 / 0.0)", "int"),
        ("inf", "f32", "(1.0 / 0.0)", "u32"),
        ("minus_inf", "float", "(-1.0 / 0.0)", "i16"),
        ("negative", "f32", "(-1.0)", "u64"),
        ("narrow", "float", "(-129.0)", "i8"),
        ("signed", "float", "9223372036854775808.0", "int"),
        ("unsigned", "float", "18446744073709551616.0", "u64"),
        ("rounded", "f32", "2147483647.0", "i32"),
    ]:
        path = OUT / f"float.{name}.g"
        path.write_text(f"""fn trap x {ty} = {{
  write "before\\n"
  let _ = {dst} x
  write "after\\n"
}}
fn main = {{ trap {value} }}
""")
        yield Case("float." + name, (path,), ("before", f"trap:2 {dst} out of range", FAULT))


def scale():
    # Over 1,024 values in main, 128 reachable functions, and a pool
    # beyond 8 KiB. All calls must retain their distinct targets.
    path = OUT / "scale.calls.g"
    functions = [f"fn step{i} x int -> int = x + {i}" for i in range(1, 128)]
    code = ["fn main = {", "  var x = 0"]
    for i in range(1, 128):
        code.extend([f"  x = step{i} x"] * 5)
    code.extend(['  let text = "' + "a" * 9000 + '"', r'  print x " " text.len "\n"', "}"])
    path.write_text("\n".join(functions + code) + "\n")
    yield Case("scale.calls", (path,), ("40640 9000",))


def layouts():
    for name in ("layouts", "inline_returns", "return_choices", "kept_values", "match_records", "fixed_arr", "fixed_index", "generic", "refs", "snapshot",
                 "views", "slice_bounds", "stacks", "tuple_backing", "buffer_full", "variants", "options", "tagged",
                 "heads", "tuples", "large_frame", "opt_ref", "held", "ref_owner", "tails", "held_growth",
                 "codec", "codec_limit", "codec_link", "extents", "document", "digests"):
        path = Path("tests/compiler") / (name + ".g")
        yield Case("layout." + name, (path,), markers(path, "run"))

    # Each nested call holds eight buffers over the next call. The
    # first and last values on each level expose an overlapping slot.
    for extra in range(2):
        path = OUT / f"limit{64 + extra}.g"
        parts = []
        for level in range(8):
            fn = "main" if not level else f"nest{level}"
            parts.append(f"fn {fn} = {{")
            for i in range(8 + (extra if level == 7 else 0)):
                parts.append(f"  var b{i} = buffer byte")
                parts.append(f"  push b{i} {8 * level + i}")
            if level < 7:
                parts.append(f"  nest{level + 1} ()")
            parts.append('  print b0[0] " " b7[0] "\\n"')
            if not level:
                parts.append("  exit 0")
            parts.append("}")
        path.write_text("\n".join(parts) + "\n")
        lines = tuple(f"{i} {i + 7}" for i in range(56, -1, -8))
        if extra:
            lines = ("nest7:17 all 64 data stacks hold a value", FAULT)
        yield Case(f"layout.limit{64 + extra}", (path,), lines)


def access(elf):
    data = subprocess.check_output([hello.LLVM / "llvm-objcopy", "-O", "binary", elf, "-"])
    flags, = struct.unpack_from("<I", data, 4)
    if flags < 4:
        return flags
    # Child tags are local to the compiler. Compare the main entry,
    # every nonempty child grant and the namespace slots they address.
    offset = (flags & ~3) - 0x40000000
    assert 64 <= offset < len(data)
    slots, entries = struct.unpack_from("<II", data, offset)
    assert 2 <= slots <= 32 and entries > 0
    start = offset + 8 + entries * 8
    end = start + (slots - 1) * 65
    assert end <= len(data)
    root, *children = struct.iter_unpack("<II", data[offset + 8:start])
    # C also emits the main coroutine as tag 1. Native tag 1 is
    # reserved. Neither may hold authority beyond the main entry.
    if children:
        assert children[0] in ((0, 0), root)
    grants = sorted(row for row in children[1:] if row != (0, 0))
    return flags & 3, root, grants, data[start:end]


def control(case):
    obj = OUT / (case.name + ".control.o")
    with obj.with_suffix(".c").open("wb") as f:
        subprocess.run(["_build/lang", "build", *case.args], stdout=f, check=True)
    elf = hello.link(obj, control=True)
    expected = access(elf)
    actual = access(OUT / (case.name + ".elf"))
    assert actual == expected, (case.name, actual, expected)
    if Path(case.args[0]).is_dir():
        trailers = []
        for source in (obj, OUT / (case.name + ".o")):
            trailer = source.with_suffix(".trailer")
            trailer.unlink(missing_ok=True)
            subprocess.run([hello.LLVM / "llvm-objcopy", "--dump-section=.garden.program=" + str(trailer),
                            source, "/dev/null"], check=True)
            trailers.append(trailer.read_bytes())
        assert len(trailers[0]) == 140 and trailers[0] == trailers[1], case.name
    return elf


FAULT_RESTART = "(a fault record; on the next start:)"


def restart(expected):
    if expected and expected[0] == "spawn_count: main 1":
        return True
    return (FAULT_RESTART in expected or len(expected) == 2 and expected[1].endswith(", on the next boot")
            or len(expected) == 4 and expected[2].endswith(", on the next boot"))


def boots(binaries, expected):
    if expected[0] == "spawn_count: main 1":
        # On the same disk both the main table and each child's own
        # table must advance independently across the compiler switch.
        assert expected[-1] == "spawn_count: main 2, on the next boot, fred 3 and 4, keeper's log 2"
        second = list(expected[:-1])
        second[0] = "spawn_count: main 2"
        second[1] = second[1].replace("fred 1", "fred 3")
        second[3] = second[3].replace("fred 2", "fred 4")
        second[4] = second[4].replace("holds 1", "holds 2")
        return sequence(binaries, (expected[:-1], second))
    if len(expected) == 4 and expected[2].endswith(", on the next boot"):
        return sequence(binaries, [expected[:2], (expected[2].removesuffix(", on the next boot"), expected[3])])
    if FAULT_RESTART in expected:
        i = expected.index(FAULT_RESTART)
        return sequence(binaries, [(*expected[:i], FAULT), (*expected[i + 1:], FAULT)])
    return sequence(binaries, [(line.removesuffix(", on the next boot"),) for line in expected])


def sequence(binaries, groups):
    # Cross the compiler boundary on a fresh disk, then reverse it.
    # The guest must have committed before the first VM exits.
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        disk = Path(tmp) / "store"
        # A boot program's path identifies its default store.
        app = Path(tmp).resolve().relative_to(Path.cwd()) / "app.bin"
        with disk.open("wb") as f:
            f.truncate(1 << 40)
        lines = []
        for path, group in zip(binaries, groups, strict=True):
            app.write_bytes(path.read_bytes())
            cmd = "console=hvc0 share=garden driver_async_probe=virtio-pci cellshare=2 -- /garden/" + str(app)
            log = subprocess.check_output(["_build/vzrun", "_build/linux/Image", "_build/initramfs.cpio",
                                           cmd, "2048", "4", f"share={Path.cwd()}", f"disk={disk}"],
                                          stderr=subprocess.STDOUT, text=True, timeout=90)
            assert log.count(": fault:") == int(FAULT in group), log
            lines.append(output(log, group))
        return "".join(lines)


# Each series uses a single binary path and a fresh disk. An older
# writer must retain fields it cannot name, including after a refusal.
SCENARIOS = {
    "chain": [
        ("chain", ("chain: read back 0 entries of 0 boots, 0 walked back by their links",
                   "chain: boot 1 committed, 100000 entries")),
        ("chain", ("chain: read back 100000 entries of 1 boots, 100000 walked back by their links",
                   "chain: boot 2 committed, 200000 entries")),
        ("chain_wide", ("persist chain: its object rewritten from an earlier form, 200000 elements, 6400024 bytes, in <n.n> ms",
                        "chain_wide: read back 200000 entries of 2 boots, 200000 walked back by their links, 0 weighed, 1 start of this form",
                        "chain_wide: boot 3 committed, 201000 entries")),
        ("chain", ("persist chain: its object is of a later form than this program's", FAULT)),
    ],
    "slice_object": [
        ("slice_object", ("slice_object: replaced 20 name bytes and 20 score bytes",)),
        ("slice_object", ("slice_object: reopened Alexandra Richardson de Oliveira",)),
        ("slice_object_wide", ("persist rows: its object rewritten from an earlier form, 1 elements, 938475408 bytes, in <n.n> ms",
                               "upgraded row: Alexandra Richardson de Oliveira, a new field on the existing row")),
        ("slice_object_wide", ("upgraded row: Alexandra Richardson de Oliveira, a new field on the existing row",)),
    ],
    "user": [
        ("user_old", ("user_old: read , age 0", "user_old: committed Ann, age 30")),
        ("user_bad", ("persist user: user has age in its entry where the program has born", FAULT)),
        ("user", ("user: read Ann, age 30, born 0, email ",
                  "user: committed Ann, born 1996, email ann@example.org")),
        ("user_old", ("user_old: read Ann, age 30", "user_old: committed Ann, age 31")),
        ("user", ("user: read Ann, age 31, born 1996, email ann@example.org",
                  "user: committed Ann, born 1996, email ann@example.org")),
    ],
    "slice_user": [
        ("slice_user_old", ()),
        ("slice_user", ("user 1: Alexandra Richardson, email , scores 5",)),
        ("slice_user_limit", ("persist user: value and padded schema are 1048496 bytes: nothing committed", FAULT)),
        ("slice_user", ("user 2: Alexandra Richardson de Oliveira, email alexandra@example.org, scores 6",)),
        ("slice_user_old", ()),
        ("slice_user", ("user 3: Alexandra Richardson de Oliveira, email alexandra@example.org, scores 6",)),
    ],
}
# More coroutines and Channels at once than the C backend has room for.
NATIVE = {"src.tests.many_sends.main", "src.tests.many_tasks.main", "src.tests.waits.main"}
MIGRATIONS = {f"src.tests.{name}.main": group for group, seq in SCENARIOS.items() for name, _ in seq}


def upgrade(paths, rows=None):
    for group, seq in SCENARIOS.items():
        names = [f"src.tests.{name}.main" for name, _ in seq]
        expected = [lines for _, lines in seq]
        for order in range(len(paths[names[0]])):
            # Use opposite compilers for old and current definitions.
            # A single-definition reopen still crosses the boundary.
            if len(set(names)) == 1:
                binaries = [paths[n][order if i % 2 == 0 else -1-order] for i, n in enumerate(names)]
            else:
                binaries = [paths[n][order if n == names[0] else -1-order] for n in names]
            sequence(binaries, expected)
        print(group, len(seq), "boots per order", flush=True)
        if rows is not None:
            for name in names:
                rows[name].update(status="ran", scenario=group)


def root_guard(expected):
    return expected and expected[0].startswith("root_limit: ") and expected[-1] == FAULT


def limit(expected):
    # 16,384 handshakes take about 45 s in C and two to four minutes in native G.
    return 600 if expected and expected[0].startswith("pair_middle:") else 90


def observe(elf, expected):
    fault = {FAULT: "BRK instruction", PANIC: "BRK instruction",
             WRITE_FAULT: "data abort, lower EL"}.get(expected[-1])
    log = hello.run(elf, "data abort, lower EL" if root_guard(expected) else fault,
                    faults=expected.count(FAULT) + int(expected[0] in ("cell_wait: ok", "lend: ok")),
                    status=2 if expected[0] == "timer: slept" else 0, limit=limit(expected))
    elf.with_suffix(".log").write_text(log)
    bounds = None
    if expected[-1] == PANIC:
        symbols = subprocess.check_output([hello.LLVM / "llvm-nm", "-S", elf], text=True)
        name = "co_main" if elf.stem.endswith(".control") else "cell_main"
        symbol = re.search(r"^([0-9a-f]+) ([0-9a-f]+) [Tt] " + name + "$", symbols, re.M)
        assert symbol, name
        begin, size = (int(s, 16) for s in symbol.groups())
        bounds = begin, begin + size
    return output(log, expected, bounds, control=elf.stem.endswith(".control"))


# The child's last send or drop is what main waits for, so main can exit
# and stop it before its own exit.
LAST_SEND = "pong: the pattern checks out", "ride_cases: ok", "ride_share: ok", "ride_two: ok", "actors: 3 results", "mail_prefetch:", "mail_batch:", "pair_middle:", "home_link:", "waits: begin", "many_sends:"


def output(log, expected, main_bounds=None, *, control=False):
    # Bedrock logs a step of the host's clock whenever one comes (bedrock/time.c).
    log = re.sub(r"^bedrock: time: stepped [+-]\d+\.\d{3} ms, round trip \d+ us\n", "", log, flags=re.M)
    if not expected:
        assert re.search(r"^bedrock: cell 0: /garden/.* shared(, started by cell 11)?\nbedrock: cell 0: exit 0:", log, re.M), log
        return ""
    # A print fixture specifies both the expanded data and total VM exits.
    if expected[-1] == "bedrock: cell 0: exit 0: exits=14 wall=<ms> ms":
        assert re.search(r"^bedrock: cell 0: exit 0: exits=14 wall=\d+ ms$", log, re.M), log[-1600:]
        expected = expected[:-1]
    fault = expected[-1] in (FAULT, PANIC, WRITE_FAULT)
    start = re.search(r"^bedrock: cell 0: /garden/.* shared(, started by cell 11)?\n", log, re.M)
    assert start, log
    text, sep, rest = log[start.end():].partition("bedrock: cell 0: ")
    # Child IDs may be reused and independent workers can finish in
    # any order. Check starts, stops and exit codes before comparing text.
    starts = {
        "snap_roots: first child sees 1, second child sees 2": ("chess", "chess2"),
        "mail_batch: checked inputs and each buffered, pending, full and closed send": (2,),
        "mail_prefetch: maximum byte window and queued reply with Memory, in both orders":
            (2, 2, 3) if control else (4, 4, 5),
        "child: 42": (2, 3),
        "words: 42": (2,),
        "single: ok": (2, 3),
        "slice_msg: local, cross-cell and reply channels preserved both strings and five i32s":
            (2 if control else 6,),
        "channel_cancel: ok": (2, 2, 2, 6, 6, 8, 8, 8, 9, 11, 8, 12) if control else
                              (2, 2, 2, 21, 21, 14, 14, 14, 15, 17, 14, 18),
        "select_send: buffered": (2, 2, 5, 6, 9, 10, 12, 13, 12) if control else
                                 (9, 9, 4, 12, 15, 16, 19, 20, 19),
        "select receivers: 19 23": (2,),
        "selected ends: 19 23": (3,),
        "select_malformed: bool record handle text points bytes end word watched answers queued shared floods beside packets":
            tuple(range(2, 10)) if control else tuple(range(25, 33)),
        "closed readers: flag ask end text bytes numbers tail next packet":
            tuple(tag for first in range(2, 28, 5) for tag in (first, first, first, first + 3)) + (10, 40, 34, 41),
        "link: 4000 byte records after a lost prefix":
            (2, 2, 3, 3, 4, 4) + (5,) * 22 + (10,) if control else
            (54, 54, 17, 17, 51, 51) + (70,) * 22 + (40,),
        "linked argument: ok": (2,),
        "arguments: 42": (2,),
        "peer 1 2": (2, 3),
        "peer closed true": (6,),
        "begun": (9 if control else 12,),
        "kept: true true 42": (2 if control else 11,),
        "typed_memory: ok": (2,),
        "pong: the pattern checks out": (2 if control else 3,),
        "lend ok": (2 if control else 3,),
        "ride_cases: ok": (2, 4, 6, 7, 8, 8, 9, 10, 11, 10, 11, 13, 15, 2, 16, 18, 18, 18, 19, 20, 21, 22) if control else
                          (15, 17, 19, 21, 22, 22, 24, 25, 26, 25, 26, 28, 30, 15, 32, 34, 34, 34, 35, 36, 37, 38),
        "ride_share: ok": (2,),
        "ride_two: ok": (2,),
        "actors: 3 results, sum 60": (2, 2, 3),
        "8 2 0 367 2": (3 if control else 12,),
        "kit 8192 extra none 4096 65536 9 5": (2, 2, 3, 4, 3),
        "moves closed open open closed": (4 if control else 23,),
        "llm_talk: a conversation grew": (2,),
        "pair: two conversations match the independent Go program": (2 if control else 27,) * 4,
        "pair_middle: changed messages refused": (2 if control else 46,) * 4,
        "room: 40 senders on a queue of 16 slots in this cell, 21 more in another":
            (3, 5, 6, 7) if control else (3, 5, 7, 8),
    }.get(expected[0])
    nested = {}
    child_ends = ()
    if expected[0].startswith("select_malformed:"):
        last = starts[-1]
        starts = (tuple(tag for tag in starts for _ in range(2)) + starts + (last + 1, last + 2, last + 3)
                  + (last + 5,) * 6 + (last + 8,) * 3 + (last + 10,) * 3)
    if expected[0].startswith("sketch: concurrent writers"):
        starts = (2, 3, 3) if control else (7, 4, 4)
        expected = ["sketch: ignored invalid stroke", *expected]
    if expected[0].startswith("scene_late:"):
        expected = [*(f"compositor: client cell {i}, " for i in (1, 2, 3)), *expected]
    if expected[0] == "select_recv: ok":
        starts = (2, 5, 6, 7, 8) if control else (16, 10, 8, 20, 21)
    if expected[0] == "live_lifetimes: exits":
        starts = (6,) * 3 if control else (23,) * 3
    if expected[0] == "waits: begin":
        starts = (2,)
    if expected[0].startswith("many_sends:"):
        starts = (4, 7, 7, 7)
    if expected[0] == "queued_wait: ok":
        starts = (3, 5) if control else (3, 6)
    lend = expected[0] == "lend: ok"
    if lend:
        starts = (2, 4, 8, 9, 11, 14) if control else (15, 17, 21, 22, 24, 27)
        child_ends = ("0", "0", "0", "0", "0", "fault")
        expected = ["duplicate:4 clone failed", *expected]
    if expected[0] == "selected ends: 19 23":
        child_ends = ("23",)
    if expected[0] == "home_link: met, and known again":
        link, transport = (5, 14) if control else (27, 187)
        starts = (link,) * 8
        nested = {transport: link}
    if expected[0] == "llm_talk: a conversation grew":
        child_ends = (None,)
    if expected[0].startswith("kit 8192"):
        child_ends = ("0", "0", "0", None, "0")
    if expected[0] == "home_workers: ok":
        # Each case prints its name, and most start a tool. Home stops a tool's
        # cell when it starts the next one, maybe before the tool's own exit.
        text = re.sub(r"^(?:home_workers: (?!ok$)|bedrock: cell [1-9]\d*: (?:/garden/|exit 0: |stopped$)).*\n", "", text, flags=re.M)
    if expected[0] == "timer: slept":
        starts = (3, 3, 4, 6) if control else (16, 16, 17, 19)
        child_ends = ("0", None, "0", "0")
        expected = [s for s in expected if s != "bedrock: cell <n>: stopped"]
    if expected[0] == "cell_wait: ok":
        starts = ((2, 3, 4, 3, 3, 3, 6, 7, 6, 8, 3, 3, 3, 11) if control else
                  (2, 7, 11, 7, 7, 7, 3, 15, 3, 16, 7, 7, 7, 10))
        child_ends = ("2", None, None, "23", None, "71", "0", "37", "0", "0", "255", "17", "41", "fault")
        expected = ["fatal: every coroutine is asleep", "  stranded: recv on channel 1", *expected]
        assert text.count("cell_wait: deliberate child faultbedrock: cell ") == 1, text
        text = text.replace("cell_wait: deliberate child faultbedrock: cell ", "bedrock: cell ")
    if expected[0].startswith("cells: buffered"):
        starts = (3, 4, 5, 6, 7, 8, 19, 10, 10, 12, 13, 14, 10, 15, 16, 13, 17, 18)
        nested = {19: 8}
    if expected[0].startswith("raw_reply:"):
        starts = (2, 3, 4, 5)
        counts = re.search(r"(\d+) went and were answered and (\d+) were refused", text)
        assert counts and int(counts[1]) > 0 and int(counts[1]) + int(counts[2]) == 24, text
    if expected[0].startswith("start_fail:"):
        starts = (2,) + (4,) * 20 + (3,)
        nested = {4: 2}
    if expected[0].startswith("start_fail:") or child_ends and "fault" in child_ends:
        text, n = re.subn(r"^bedrock: cell (\d+): fault: BRK instruction\n  esr=0x[0-9a-f]+ .*\n"
                          r"(?:  x\d+=0x[0-9a-f]+ .*\n){8}  sp=0x[0-9a-f]+\n",
                          r"bedrock: cell \1: trapped\n", text, flags=re.M)
        assert n == 1, text
    if expected[0].startswith("spawn_bench:"):
        starts = (2,) * 20 + ("fred",) * 62
        expected = [*expected, "spawn_bench: 20 pairs through CELL_READY, named <us> us, bound <us> us"]
    if expected[0].startswith("vault_bench:"):
        starts = ("vault",)
    if expected[0].startswith("spawn_count:"):
        starts = ("fred", "fred", "spawn_count", 4, 4, 4, 4)
    if expected[-1].startswith("upgraded row:"):
        starts = ("reader",)  # its reply is a last send, as in LAST_SEND
    if starts:
        seen = []
        live = {}
        lines = []
        # A child may finish its last send before the parent exits
        # and log its exit afterwards. Check the same ID and status
        # in either order. Keep the parent's output boundary intact.
        late = (line for line in rest.splitlines(keepends=True)
                if re.match(r"bedrock: cell [1-9]\d*: exit ", line)
                or (lend and re.fullmatch(r"bedrock: cell [1-9]\d*: stopped\n", line)))
        for line in chain(text.splitlines(keepends=True), late):
            child = re.fullmatch(r"bedrock: cell (\d+): /garden/.*(?:#(\d+)|\.([a-z_0-9]+)), \d+ bytes at "
                                 r"0x[0-9a-f]+, \d+ shared, spawned by cell (\d+)\n", line)
            end = re.fullmatch(r"bedrock: cell (\d+): (?:exit (\d+): exits=\d+ wall=\d+ ms|stopped)\n", line)
            if child:
                assert child[1] not in live, text
                live[child[1]] = len(seen)
                tag = int(child[2]) if child[2] else child[3]
                assert (0 if child[4] == "0" else seen[live[child[4]]]) == nested.get(tag, 0), text
                seen.append(tag)
            elif trap := re.fullmatch(r"bedrock: cell (\d+): trapped\n", line):
                i = live.pop(trap[1])
                if child_ends:
                    assert child_ends[i] == "fault", text
                    continue
                assert expected[0].startswith("start_fail:") and seen[i] == 3, text
                lines.append(FAULT + "\n")
            elif end:
                assert end[1] in live, line
                i = live.pop(end[1])
                if lend and i in (0, 1, 3, 4):
                    # paint, ordered and forward return their loans before exit.
                    # release_reader_sender only drops its writer. The parent can
                    # finish its pixel or FIFO checks and release these children first.
                    assert end[2] in ("0", None), text
                elif expected[0].startswith("spawn_bench:") and i < 20:
                    # idle returns normally. Its last writer drops before exit,
                    # so the parent can verify the reply and release the Cell
                    # first. Both named readers call exit with the writer live.
                    assert end[2] in ("0", None), text
                elif child_ends:
                    assert end[2] == child_ends[i], text
                elif expected[0].startswith("cells: buffered") and seen[i] == 6:
                    assert end[2] is None, text
                elif expected[0].startswith("actors:") and i == 2:
                    assert end[2] is None, text
                    lines.append(f"bedrock: cell {end[1]}: stopped ...\n")
                elif starts == ("reader",) or expected[0].startswith(("link:", "raw_reply:", "channel_cancel:", "select_recv:", "select_send:", "lend ok", *LAST_SEND)) or (expected[0].startswith("cells: buffered") and seen[i] in (17, 18, 19)):
                    assert end[2] in (None, "0"), text
                elif starts == ("vault",):
                    assert end[2] is None, text
                else:
                    assert end[2] == ("42" if expected[0] == "child: 42" and i == 1 else "0"), text
            else:
                lines.append(line)
        # The C and native compilers number intervening functions differently in room.
        # relay releases leaf and main releases hoard and spender.
        # Each can finish first or be stopped by the parent exit.
        if expected[0].startswith("cells: buffered"):
            assert all(seen[i] in (17, 18, 19) for i in live.values()), text
        if starts in (("vault",), ("reader",)) or expected[0].startswith(("link:", "raw_reply:", "channel_cancel:", "select_recv:", "select_send:", "cells: buffered", "lend ok", *LAST_SEND)):
            # Stops can be logged before or after the parent's exit.
            stopped = re.findall(r"^bedrock: cell (\d+): stopped$", rest, re.M)
            assert sorted(live) == sorted(stopped), rest
        else:
            assert not live, text
        if expected[0].startswith("home_link:"):
            # A connection that ends in the noise takes its transports with it.
            seen = [tag for tag in seen if tag != transport]
        assert tuple(seen) == starts, text
        text = "".join(lines)
    if expected[-1] == WRITE_FAULT or root_guard(expected):
        # Distinguish a write to a read-only clone from a write past a
        # persistent run. The latter faults on the first guard byte.
        assert sep and rest.startswith("fault: data abort, lower EL\n"), rest
        record = re.search(r"esr=(0x[0-9a-f]+) elr=0x[0-9a-f]+ far=(0x[0-9a-f]+)", rest)
        assert record, rest
        syndrome, address = (int(x, 16) for x in record.groups())
        if root_guard(expected):
            assert syndrome == 0x92000046 and 0x810000000000 <= address < 0x810100000000, record
            assert address % (2 << 20) == 0, record
        else:
            assert syndrome == 0x9200004f and 0x8000000000 <= address < 0xc000000000, record
    else:
        normal = "exit 2:" if expected[0] == "timer: slept" else "exit 0:"
        assert sep and rest.startswith("fault: BRK" if fault else normal), rest
        if expected[0].startswith("pong:"):
            # Each of 1,000 round trips is one doorbell for main: the send,
            # the pull of the reply and the WAIT for it.
            assert int(re.match(r"exit 0: exits=(\d+)", rest)[1]) < 1500, rest
    if expected[-1] == PANIC:
        pc = int(re.search(r"elr=(0x[0-9a-f]+)", rest)[1], 16)
        assert main_bounds and main_bounds[0] <= pc < main_bounds[1], (hex(pc), main_bounds)
    if expected[0].startswith("link_bench:"):
        group = [line.removesuffix(" (three such lines)") for line in expected[3:7]]
        expected = [*expected[:3], *(group[:2] * 3), *(group[2:] * 3), *expected[7:]]
    lines = expected[:-1] if fault else expected
    # Both outputs must match the entire transcript, including newlines.
    # Only decimal fields explicitly declared variable may differ.
    long_line = ("long: 0123456789 (the ten digits 420 times, 4,200 bytes, "
                 "then the newline: 4,207 bytes in two WRITEs of 4,096 and 111)")
    lines = ["long: " + "0123456789" * 420 if line == long_line else line for line in lines]
    pattern = re.escape("".join(line + "\n" for line in lines))
    for slot in ("<us>", "<ms>", "<ns>", "<ticks>", "<n>"):
        pattern = pattern.replace(slot, r"\d+")
    pattern = pattern.replace(re.escape("<n.n>"), r"\d+\.\d")
    pattern = pattern.replace(re.escape("<n.nn>"), r"\d+\.\d{2}")
    assert re.fullmatch(pattern, text), (lines, text)
    return text


def test(case, compile, row):
    path = OUT / (case.name + ".in")
    command = ["_build/lang", "check"] if case.check_only else [EXPORT, "--program"]
    p = subprocess.run([*command, *case.args, *([] if case.check_only else [path])],
                       capture_output=True, text=True)
    if not case.check_only and p.returncode == 1 and "unsupported native input" in p.stderr:
        row["reason"] = p.stderr.rstrip()
        return "unsupported"
    assert (p.returncode, p.stderr) == (case.code, case.error), (case.code, case.error, p.returncode, p.stderr)
    if case.code:
        assert case.check_only or not path.stat().st_size
        return "diagnostic"
    if case.check_only:
        if case.report:
            assert p.stdout == case.report, (case.report, p.stdout)
        return "checked"
    obj = path.with_suffix(".o")
    obj.write_bytes(compile(path.read_bytes()))
    elf = hello.link(obj)
    if case.name.startswith("model.") or case.name.removeprefix("src.") in models.MAINS:
        for key, compiled in (("control", control(case)), ("native", elf)):
            binary = compiled.with_suffix(".bin")
            subprocess.run([hello.LLVM / "llvm-objcopy", "-O", "binary", compiled, binary], check=True)
            row[key] = models.run(case.name, binary, OUT)
        assert row["control"] == row["native"], row
        if case.name.startswith("model."):
            return "ran"
        row["runnable"] = False
        row["admission"] = "refused without model"
        return "linked"
    if case.name in MIGRATIONS or case.name in catalog.CASES:
        for compiled in [control(case), elf]:
            subprocess.run([hello.LLVM / "llvm-objcopy", "-O", "binary", compiled, compiled.with_suffix(".bin")], check=True)
        return "linked"
    if not case.output:
        if Path(case.args[0]).is_dir():
            control(case)
        return "linked"
    if restart(case.output):
        pair = []
        for compiled in [control(case), elf]:
            binary = compiled.with_suffix(".bin")
            subprocess.run([hello.LLVM / "llvm-objcopy", "-O", "binary", compiled, binary], check=True)
            assert binary.read_bytes()[4:8] == b"\1\0\0\0"
            pair.append(binary)
        row["control_first"] = boots(pair, case.output)
        row["native_first"] = boots(pair[::-1], case.output)
        return "ran"
    if case.name not in NATIVE:
        row["control"] = observe(control(case), case.output)
    row["native"] = observe(elf, case.output)
    return "ran"


def run(compile):
    OUT.mkdir(parents=True, exist_ok=True)
    rows = {}
    for case in chain(language(), programs(), scalars(), floats(), byte_ops(), memory(), tasks(), layouts(), scale(), model_cases()):
        assert case.name not in rows, case
        row = rows[case.name] = dict(negative=bool(case.code), runnable=bool(case.output) or case.name in MIGRATIONS or case.name in catalog.CASES)
        if case.name in SOURCE_ONLY:
            row.update(status="source only", runnable=False)
            continue
        if case.output:
            row["expected"] = case.output
        try:
            row["status"] = test(case, compile, row)
        except (AssertionError, subprocess.SubprocessError) as e:
            row.update(status="failed", reason=str(e))
            print("FAILED", case.name, str(e)[-900:], flush=True)
    # Preserve the individual results even if a group boot fails.
    report = OUT / "results.json"
    report.write_text(json.dumps(rows, indent=2) + "\n")
    missing = (set(MIGRATIONS) | catalog.CASES | SOURCE_ONLY) - rows.keys()
    assert not missing, sorted(missing)
    if all(rows[name]["status"] == "linked" for name in MIGRATIONS):
        upgrade({name: [OUT / (name + suffix) for suffix in (".control.bin", ".bin")]
                 for name in MIGRATIONS}, rows)
    if all(rows[name]["status"] == "linked" for name in catalog.CASES):
        catalog.run(OUT, control=True)
        for name in catalog.CASES:
            if name in models.SERVICES:
                rows[name].update(runnable=False, admission="refused without model")
            elif name == models.ASK:
                rows[name].update(status="ran", scenario="missing model channel")
            else:
                rows[name].update(status="ran", scenario="programs")
    report.write_text(json.dumps(rows, indent=2) + "\n")
    for group in ("lang", "tree", "src", "scalar", "float", "bytes", "memory", "tasks", "layout", "scale", "model"):
        items = [row for name, row in rows.items() if name.startswith(group + ".")]
        print(group, len(items), "negative", sum(r["negative"] for r in items),
              "runnable", sum(r["runnable"] for r in items),
              dict(Counter(r["status"] for r in items)))
    print("Native suite report", report)
    incomplete = [name for name, row in rows.items()
                  if row["status"] in ("failed", "unsupported")
                  or (row["runnable"] and row["status"] != "ran")]
    assert not incomplete, (report, incomplete)
    return rows
