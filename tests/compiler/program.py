"""Compile ordinary checked G programs in an isolated compiler cell."""
from pathlib import Path
import struct
import subprocess

import catalog
import hello
import test
import suite

BUILD = test.BUILD


def programs(run, *, batch=False):
    target = (BUILD / "target.bin").read_bytes()

    def visit(peer):
        run(lambda data, error=None: test.request(peer, target, data, mode=9, error=error))

    test.session(visit, batch=batch)


def layouts(compile):
    path = BUILD / "layouts.in"
    subprocess.run([BUILD / "export", "--program", "tests/compiler/layouts.g", path], check=True)
    data = path.read_bytes()
    # Outer contains a forward reference to Inner. Corrupt one checked
    # size, alignment, field offset or type at a time, then retry unchanged.
    assert struct.unpack_from("<HHHHq", data, 8) == (51, 1, 1, 16, 24)
    for i, offset, value in ((0, 8, 23), (1, 2, 8), (2, 8, 1), (2, 6, 16), (2, 6, 255), (2, 7, 4)):
        bad = bytearray(data)
        bad[8 + 16 * i + offset] = value
        compile(bad, "invalid layout")
    assert compile(data) == compile(data)

    # Each option wraps two references to the same type. Measure
    # a few dozen layouts even though the final value spans 8 MiB.
    source = BUILD / "repeated.g"
    bindings = ["let x0 = Some ({ true, false })"]
    for i in range(1, 22):
        bindings.append(f"let x{i} = Some ({{ x{i - 1}, x{i - 1} }})")
    source.write_text("fn main = {\n" + "\n".join(bindings) + "\nlet _ = x21\n}\n")
    repeated = BUILD / "repeated.in"
    subprocess.run([BUILD / "export", "--program", source, repeated], check=True)
    records = struct.iter_unpack("<HHHHq", repeated.read_bytes()[8:])
    assert max(size for op, _, _, _, size in records if op == 51) == 2**23 - 1


def floats(compile):
    path = BUILD / "floats.in"
    subprocess.run([BUILD / "export", "--program", "tests/compiler/floats.g", path], check=True)
    data = path.read_bytes()
    # A binary32 literal must have no bits outside its low word.
    # Remainder and bitwise complement are invalid on either precision.
    for ty, op, pos, value in ((13, 4, 12, 1), (13, 33, 0, 34), (14, 45, 0, 44)):
        bad = bytearray(data)
        i = next(i for i in range(8, len(data), 16) if data[i] == op and data[i + 6] == ty)
        bad[i + pos] = value
        compile(bad, "bad checked operation")
    assert compile(data) == compile(data)


def roots(compile):
    path = BUILD / "roots.in"
    # Roots and private records cannot own the same default store.
    conflict = BUILD / "conflict.g"
    conflict.write_text("persist count int\nfn main = {\n  count = recordretry 1\n  commit count\n}\n")
    reason = "private records and persistent roots need separate stores"
    result = subprocess.run(["_build/lang", "build", conflict], capture_output=True, text=True)
    assert (result.returncode, result.stderr) == (2, f"E030 ?:0 Persistent {reason}\n")
    result = subprocess.run([BUILD / "export", "--program", conflict, path], capture_output=True, text=True)
    assert (result.returncode, result.stderr) == (2, f"E030 ?:0 Persistent {reason}\n")

    # The compiler cell checks its input again. A negation has the operand
    # and the result of recordretry, whose record takes its place.
    def record(text, op):
        conflict.write_text(text)
        subprocess.run([BUILD / "export", "--program", conflict, path], check=True)
        data = path.read_bytes()
        return data, next(i for i in range(8, len(data), 16) if data[i] == op)

    data, call = record("fn main = {\n  let _ = recordretry 1\n}\n", 37)
    call = data[call:call + 16]
    data, negation = record("persist count int\nfn main = {\n  var x = 1\n  count = -x\n  commit count\n}\n", 45)
    compile(data[:negation] + call + data[negation + 16:], reason)

    subprocess.run([BUILD / "export", "--program", "src", "tests.settings.main", path], check=True)
    data = path.read_bytes()
    # A scalar schema must match its destination. A commit of two roots
    # cannot refer to an unknown root, repeat one or split the transaction.
    assert struct.unpack_from("<HHHHq", data, 8) == (71, 3, 1, 1, 0)
    shape = next(i for i in range(8, len(data), 16) if data[i] == 81)
    assert data[shape + 16] == 36 and data[shape + 24] == 1
    # The type and full name for a development start's warning follow.
    assert struct.unpack_from("<HHH", data, shape + 32)[0::2] == (38, 3)
    first = next(i for i in range(8, len(data), 16) if data[i] == 76)
    assert data[first + 16] == 76
    for offset, value, reason in ((16, 2, "invalid global"),
                                  (shape + 24, 2, "invalid global"),
                                  (shape + 4, 0, "invalid global"),
                                  (shape + 36, 0, "invalid global"),
                                  (first + 4, 3, "bad commit root"),
                                  (first + 20, 1, "bad commit group"),
                                  (first + 24, 1, "bad commit group")):
        bad = bytearray(data)
        bad[offset] = value
        compile(bad, reason)
    assert compile(data) == compile(data)


def handles(compile):
    path = BUILD / "memory.in"
    subprocess.run([BUILD / "export", "--program", "tests/compiler/memory.g", path], check=True)
    data = path.read_bytes()
    # A moved binding can only hold zero. Changing slice u64 into
    # slice cap must also be rejected, despite the identical alignment.
    bad = bytearray(data)
    i = next(i for i in range(8, len(data), 16) if data[i] == 4 and data[i + 6] == 15)
    bad[i + 8] = 1
    compile(bad, "bad checked operation")
    bad = bytearray(data)
    i = next(i for i in range(8, len(data), 16) if data[i] == 52 and data[i + 6] == 12)
    bad[i + 6] = 15
    compile(bad, "bad builtin")
    assert compile(data) == compile(data)


def choices(compile):
    path = BUILD / "choices.in"
    subprocess.run([BUILD / "export", "--program", "lang/test/build_select.g", path], check=True)
    data = path.read_bytes()
    # Registration count and arm sequence must agree before any code runs.
    start = next(i for i in range(8, len(data), 16) if data[i] == 37 and data[i + 4] == 80)
    for offset, value in ((-24, 33), (-24, 2), (4, 84)):
        bad = bytearray(data)
        bad[start + offset] = value
        compile(bad, "bad select")
    assert compile(data) == compile(data)

    # What a message must satisfy follows one offer, and describes a type.
    subprocess.run([BUILD / "export", "--program", "tests/compiler/cap_select.g", path], check=True)
    data = path.read_bytes()
    i = next(i for i in range(8, len(data), 16) if data[i] == 37 and data[i + 4] == 123)
    bad = bytearray(data[:i] + data[i:i + 16] + data[i:])
    struct.pack_into("<I", bad, 4, (len(bad) - 8) // 16)
    compile(bad, "bad select")
    # A type out of range, a missing schema, and a role past the third.
    for offset, value in ((8, 255), (10, 1), (12, 4)):
        bad = bytearray(data)
        bad[i + offset] = value
        compile(bad, "bad builtin")


def tasks(compile):
    path = BUILD / "tasks.in"
    subprocess.run([BUILD / "export", "--program", "tests/compiler/tasks.g", path], check=True)
    data = path.read_bytes()
    # A task may only start a private function with a matching signature.
    i = next(i for i in range(8, len(data), 16) if data[i] == 95)
    for offset, value in ((6, 1), (4, 1), (4, 255), (8, 5)):
        bad = bytearray(data)
        bad[i + offset] = value
        compile(bad, "bad checked operation")
    assert compile(data) == compile(data)

    # Each optional handle needs a tag and a drop. The 65th entry
    # must fail before the scheduler can be given a partial plan.
    source = BUILD / "task_owners.g"
    for extra in (False, True):
        fields = ", ".join(f"f{i} opt wchan int" for i in range(32))
        body = ""
        if extra:
            fields += ", extra wchan int"
            body = "extra = tx"
        source.write_text(f"type Result = rec {fields}\n"
                          f"fn work tx wchan int -> Result = Result {{ {body} }}\n"
                          "fn main = { let tx, rx = channel int; let t = spawn coro work tx; drop t; drop rx }\n")
        subprocess.run([BUILD / "export", "--program", source, path], check=True)
        if extra:
            compile(path.read_bytes(), "bad checked operation")
        else:
            assert compile(path.read_bytes())

    subprocess.run([BUILD / "export", "--program", "tests/compiler/messages.g", path], check=True)
    data = path.read_bytes()
    i = next(i for i in range(8, len(data), 16) if data[i] == 37 and data[i + 4] == 110)
    # A local byte copy cannot transport a capability or use the word queue.
    for ty in (1, 15, 65535):
        bad = bytearray(data)
        struct.pack_into("<q", bad, i + 8, ty)
        compile(bad, "bad builtin")


def private_stacks(compile):
    path = BUILD / "task_arrays.in"
    subprocess.run([BUILD / "export", "--program", "tests/compiler/task_arrays.g", path], check=True)
    data = path.read_bytes()
    # A function record carries twice the number of its data stacks, and
    # each parameter that needs one has its place among them.
    records = range(8, len(data), 16)
    fn = next(i for i in records if data[i] == 1 and data[i + 4] == 2)
    param = next(i for i in records if data[i] == 2)
    for index, count, reason in ((fn, 65 * 2, "bad data stack count"),
                                 (fn, 0, "bad parameter slot"),
                                 (param, 64, "bad parameter slot")):
        bad = bytearray(data)
        struct.pack_into("<Q", bad, index + 8, count)
        compile(bad, reason)

    # Two large tasks fit as siblings, but the same two frames nested
    # on one stack exceed the cell limit. Reject a checked call cycle.
    source = BUILD / "frames.g"
    path = BUILD / "frames.in"
    worker = Path("tests/compiler/task_frames.g").read_text()
    for nested in (False, True):
        body = worker if nested else worker.replace("leaf xs[0]", "xs[0] + 1")
        source.write_text(body.replace("arr 4096", "arr 65536"))
        subprocess.run([BUILD / "export", "--program", source, path], check=True)
        data = path.read_bytes()
        if not nested:
            assert compile(data)
            continue
        compile(data, "cell stack capacity")
        call = next(i for i in range(8, len(data), 16) if data[i] == 26)
        bad = bytearray(data)
        struct.pack_into("<H", bad, call + 4, 2)
        compile(bad, "recursive native call")


def tuple_storage(compile):
    path = BUILD / "tuple_backing.in"
    subprocess.run([BUILD / "export", "--program", "tests/compiler/tuple_backing.g", path], check=True)
    data = path.read_bytes()
    # A one-leaf tuple needs one private slot. Scope offers are
    # one-based indices into the same task's stack reservation.
    for op, value in ((102, 0), (102, 3), (102, 1 << 63), (103, 0), (103, 65)):
        i = next(i for i in range(8, len(data), 16) if data[i] == op)
        bad = bytearray(data)
        struct.pack_into("<Q", bad, i + 8, value)
        compile(bad, "bad checked operation")


def holders(compile):
    path = BUILD / "held.in"
    subprocess.run([BUILD / "export", "--program", "tests/compiler/held.g", path], check=True)
    data = path.read_bytes()
    # A fixed record containing a string must own its backing. A push
    # must close with its own buffer and a field must match its parent.
    rows = [(i, *struct.unpack_from("<HHHHq", data, i)) for i in range(8, len(data), 16)]
    header, box = next((i, ty) for i, op, shape, kind, ty, size in rows
                       if (op, shape, kind, size) == (51, 2, 1, 48))
    make = next(i for i, op, _, _, ty, _ in rows if op == 77 and ty == box)
    field = next(i for i, op, _, ordinal, _, parent in rows if op == 53 and ordinal == 1 and parent == box)
    push = next(i for i, op, *_ in rows if op == 80)
    for i, pos, value, reason in ((header, 2, 1, "invalid layout"),
                                  (make, 4, 65, "bad checked operation"),
                                  (field, 4, 2, "bad checked operation"),
                                  (push, 8, box, "bad checked operation")):
        bad = bytearray(data)
        bad[i + pos] = value
        compile(bad, reason)
    assert compile(data) == compile(data)


def codecs(compile):
    path = BUILD / "codec.in"
    subprocess.run([BUILD / "export", "--program", "tests/compiler/codec.g", path], check=True)
    data = path.read_bytes()
    # A schema cannot come from a string value. Reject an empty
    # descriptor, wrong destination or mismatched optional payload.
    for op, id_, pos, value, reason in ((81, 0, 4, 0, "bad message schema"),
                                        (81, 0, 0, 35, "bad literal length"),
                                        (37, 48, 10, 65, "bad builtin"),
                                        (37, 49, 8, 3, "bad builtin")):
        bad = bytearray(data)
        i = next(i for i in range(8, len(data), 16) if data[i] == op and (not id_ or data[i + 4] == id_))
        bad[i + pos] = value
        compile(bad, reason)
    assert compile(data) == compile(data)


def children(compile):
    path = BUILD / "child.in"
    subprocess.run([BUILD / "export", "--program", "tests/compiler/child.g", path], check=True)
    data = path.read_bytes()
    start = next(i for i in range(8, len(data), 16) if data[i] == 97)
    spawn = next(i for i in range(8, len(data), 16) if data[i] == 96)
    for offset, value in ((spawn + 4, 1), (spawn + 4, 255), (spawn + 8, 1)):
        bad = bytearray(data)
        bad[offset] = value
        compile(bad, "bad checked operation")
    bad = bytearray(data[:start] + data[start + 16:])
    struct.pack_into("<I", bad, 4, (len(bad) - 8) // 16)
    compile(bad, "missing root start")
    assert compile(data) == compile(data)
    path = BUILD / "words.in"
    subprocess.run([BUILD / "export", "--program", "tests/compiler/words.g", path], check=True)
    data = path.read_bytes()
    spawn = next(i for i in range(8, len(data), 16) if data[i] == 96)
    assert struct.unpack_from("<Q", data, spawn + 8) == (0x09A3,)  # count, rchan, wchan, int
    # Missing, reserved, wrong type, extra, missing name and high bits.
    for shape in (0x093, 0x9B3, 0xE9A3, 0x109A3, (1 << 36) | 0x9A3, (2 << 36) | 0x9A3):
        bad = bytearray(data)
        struct.pack_into("<Q", bad, spawn + 8, shape)
        compile(bad, "bad checked operation")


def named(compile):
    path = BUILD / "spawn_bench.in"
    subprocess.run([BUILD / "export", "--program", "src", "tests.spawn_bench.main", path], check=True)
    data = path.read_bytes()
    spaces = next(i for i in range(8, len(data), 16) if data[i] == 88)
    # The unnamed worker has no grants. Only the last entry can
    # read the shared namespace, and it cannot write it.
    count, entries = struct.unpack_from("<II", data, spaces + 24)
    assert count == 2 and entries == 6
    rows = spaces + 40
    assert [struct.unpack_from("<II", data, rows + j * 16) for j in range(entries)] == [
        (1, 1), (0, 0), (0, 0), (0, 0), (1, 1), (3, 1)]
    for offset, value, reason in ((32, 1, "bad child access"), (84, 3, "bad child access"),
                                  (80, 1, "unbound root")):
        bad = bytearray(data)
        bad[rows + offset] = value
        compile(bad, reason)
    assert compile(data) == compile(data)


def program_arguments(compile):
    # Import and forward a single Program without an enclosing record.
    source = BUILD / "forward.g"
    path = source.with_suffix(".in")
    for signature, call in (
        ("p cap prog0", "p ()"),
        ("p opt cap prog0", "(try p) ()"),
        ("input rchan cap prog0", "relay (try recv input)"),
    ):
        source.write_text("fn relay p cap prog0 = { drop p }\n"
                          f"fn main {signature} = {{ let child = try spawn prog {call}; assert try await child == 0 }}\n")
        subprocess.run([BUILD / "export", "--program", source, path], check=True)
        compile(path.read_bytes())

    # A record carrying a writer requires exactly one direction.
    path = BUILD / "ask.in"
    subprocess.run([BUILD / "export", "--program", "src", "tests.ask.main", path], check=True)
    data = path.read_bytes()
    pos = next(i for i in range(8, len(data), 16) if data[i] == 37 and data[i + 4] == 90)
    for malformed in (0, 5, 17):
        bad = bytearray(data)
        bad[pos + 10] = malformed
        compile(bad, "bad builtin")

    # These three independently compiled programs are exercised together
    # by catalog.run on both link paths. Reject a mismatched direction,
    # a namespace without its main entry, and malformed spawn metadata.
    for root in ("prog_reader", "prog_spawn"):
        path = BUILD / f"{root}.in"
        subprocess.run([BUILD / "export", "--program", "src", f"tests.{root}.main", path], check=True)
        data = path.read_bytes()
        op = 97 if root == "prog_reader" else 98
        pos = next(i for i in range(8, len(data), 16) if data[i] == op)
        for direction in (0, 4 if op == 97 else 3):
            bad = bytearray(data)
            bad[pos + 8] = direction
            compile(bad, "bad checked operation")
        if op == 98:
            bad = bytearray(data)
            bad[pos] = 104  # A digest cannot serve as a borrowed Program.
            compile(bad, "bad checked operation")
        if op == 97:
            bad[pos + 8] = 1
            compile(bad, "wrong program direction")
            spaces = next(i for i in range(8, len(data), 16) if data[i] == 88)
            bad = bytearray(data)
            bad[spaces + 4] = 0
            compile(bad, "bad namespace table")

    # A nested held argument has exactly one attachment. Reject an
    # omitted role, extra roles and a swapped-out checked input type.
    for root, op in (("entry_note", 97), ("entry", 98)):
        path = BUILD / f"{root}.in"
        subprocess.run([BUILD / "export", "--program", "src", f"tests.{root}.main", path], check=True)
        data = path.read_bytes()
        pos = next(i for i in range(8, len(data), 16) if data[i] == op and data[i + 8] == 20)
        for direction in (4, 84):
            bad = bytearray(data)
            bad[pos + 8] = direction
            compile(bad, "bad checked operation")
        if op == 98:
            bad = bytearray(data)
            struct.pack_into("<H", bad, pos + 4, 65535)
            compile(bad, "bad checked operation")

    # The unnamed child of plain has no independent store. It cannot
    # gain one through a well-formed but inconsistent access row.
    subprocess.run([BUILD / "export", "--program", "lang/test/tree_bound_print", "app.plain", path], check=True)
    bad = bytearray(path.read_bytes())
    spaces = next(i for i in range(8, len(bad), 16) if bad[i] == 88)
    bad[spaces + 4 * 16 + 8] = 1
    compile(bad, "bad child access")


def digests(compile):
    path = BUILD / "digests.in"
    subprocess.run([BUILD / "export", "--program", "tests/compiler/digests.g", path], check=True)
    data = path.read_bytes()
    # The two references to the image agree. The worker, root program
    # and worker source each have their own nonzero checked digest.
    starts = [i for i in range(8, len(data), 16) if data[i] == 35 and data[i + 6] != 4]
    values = [b"".join(data[j+8:j+16] for j in range(i+16, i+80, 16)) for i in starts]
    assert values[:2] == [bytes.fromhex("ab" + "00" * 30 + "cd")] * 2
    assert len(values) == 5 and len(set(values)) == 4 and bytes(32) not in values
    for offset, value in ((6, 1), (8, 31)):
        bad = bytearray(data)
        bad[starts[0] + offset] = value
        compile(bad, "bad digest layout" if offset == 6 else "bad digest type")
    obj = compile(data)
    assert all(value in obj for value in values)


def packed(compile):
    path = BUILD / "packed.in"
    subprocess.run([BUILD / "export", "--program", "lang/test/build_packed.g", path], check=True)
    data = path.read_bytes()
    arms = [i for i in range(8, len(data), 16) if data[i] == 82]
    assert len(arms) == 5
    # No duplicate tags, absent payload ranges or missing fixed layouts.
    for offset, value in ((arms[1] + 8, 0), (arms[0] + 2, 0), (8 + 3 * 16 + 8, 255)):
        bad = bytearray(data)
        bad[offset] = value
        compile(bad, "invalid layout")
    assert compile(data) == compile(data)


def assets(compile):
    path = BUILD / "assets.in"
    subprocess.run([BUILD / "export", "--program", "src", "tests.compiler.assets.main", path], check=True)
    data = path.read_bytes()
    start = next(i for i in range(8, len(data), 16) if data[i] == 86)
    assert struct.unpack_from("<H", data, start + 4) == (64,)
    for offset, value, error in ((4, 63, "bad asset table"), (16, 37, "bad asset id")):
        bad = bytearray(data)
        bad[start + offset] = value
        compile(bad, error)
    bad = bytearray(data)
    bad[start + 80:start + 144] = data[start + 16:start + 80]
    compile(bad, "bad metadata")
    assert compile(data) == compile(data)


def mapped_root(compile):
    path = BUILD / "mapped.in"
    subprocess.run([BUILD / "export", "--program", "src", "tests.grow_lost.main", path], check=True)
    data = path.read_bytes()
    root = next(i for i in range(8, len(data), 16) if data[i] == 71)
    shape = next(i for i in range(root, len(data), 16) if data[i] == 81)
    # The growable root cannot own a stack slot or be tagged as an array.
    assert data[shape + 24] == 21
    for offset, value in ((root + 8, 1), (shape + 24, 20)):
        bad = bytearray(data)
        bad[offset] = value
        compile(bad, "invalid global")
    assert compile(data) == compile(data)


def inline_limits(compile):
    path = BUILD / "inline_returns.in"
    subprocess.run([BUILD / "export", "--program", "tests/compiler/inline_returns.g", path], check=True)
    data = path.read_bytes()
    scope = next(i for i in range(8, len(data), 16) if data[i] == 99)
    # An early return may not branch outside its inlined callback.
    bad = bytearray(data)
    bad[scope] = 100
    compile(bad, "bad checked operation")
    bad[scope] = 101
    compile(bad, "bad end type")
    struct.pack_into("<H", bad, scope + 6, 0)
    compile(bad, "bad control structure")
    # The first find callback returns Pair. A local return of the
    # wrong type must fail even when the enclosing scope is valid.
    leave = next(i for i in range(scope, len(data), 16)
                 if data[i] == 100 and struct.unpack_from("<H", data, i + 6)[0] >= 16)
    bad = bytearray(data)
    struct.pack_into("<H", bad, leave + 6, 1)
    compile(bad, "bad checked operation")


def global_limits(compile):
    path = BUILD / "many_globals.g"
    checked = BUILD / "many_globals.in"
    for n in (1024, 1025):
        names = [f"item{i}" for i in range(n)]
        # 1008 global arrays, 507 local arrays, 5 object layouts and 16 reserved IDs.
        # Use each distinct type in an operand, including IDs above 255.
        lines = [f"global {name} arr {i + 1} byte" if i < 1008 else f"global {name} int"
                 for i, name in enumerate(names)]
        values = [name + ".len" if i < 1008 else name for i, name in enumerate(names)]
        lines[1008] = "persist item1008 Document"
        values[1008] = "item1008.count"
        lines.extend(["type Document = rec cover obj Child, count int", "type Child = rec number int"])
        groups = []
        for i in range(0, n, 32):
            groups.append(f"(part{i} ())")
            first = 1009 + (len(groups) - 1) * 16
            shapes = [f"(arr {j} byte).len" for j in range(first, min(first + 16, 1516))]
            lines.append(f"fn part{i} -> int = " + " + ".join(values[i:i + 32] + shapes))
        lines.append("fn main = { let _ = " + " + ".join(groups) + r"""
  newobj item1008.cover Child { 42 }
  commit item1008
  let cover = try openobj item1008.cover
  assert (objref cover).number == 42
  print "payload: ok\n"
}""")
        path.write_text("\n".join(lines) + "\n")
        result = subprocess.run([BUILD / "export", "--program", path, checked], capture_output=True)
        if n == 1024:
            assert result.returncode == 0, result.stderr
            data = checked.read_bytes()
            assert max(t for _, _, _, t, _ in struct.iter_unpack("<HHHHq", data[8:])) == 1535
            # Both object builtins reach the persistence runtime with a high layout ID.
            payloads = [v & 65535 for op, _, i, _, v in struct.iter_unpack("<HHHHq", data[8:])
                        if op == 37 and i in (173, 174)]
            assert len(payloads) == 2 and payloads[0] == payloads[1] >= 1024
            obj = checked.with_suffix(".o")
            obj.write_bytes(compile(data))
            assert obj.read_bytes() == compile(data)
            suite.observe(hello.link(obj), ["payload: ok"])
            bad = bytearray(data)
            last = max(i for i in range(8, len(data), 16) if struct.unpack_from("<H", data, i + 6)[0] == 1535)
            struct.pack_into("<H", bad, last + 6, 1536)
            compile(bad, "unsupported program type")
            extra = struct.pack("<HHHHq", 71, 1, 1025, 1, 0)
            suffix = next(i for i in range(8, len(data), 16) if data[i] == 1)
            bad = bytearray(data[:suffix] + extra + data[suffix:])
            struct.pack_into("<I", bad, 4, (len(bad) - 8) // 16)
            compile(bad, "invalid global")
        else:
            assert result.returncode == 1 and b"global layout or capacity" in result.stderr
            assert not checked.stat().st_size


def long_literal(compile):
    path = BUILD / "long_literal.g"
    checked = BUILD / "long_literal.in"
    literal = "x" * 65536
    path.write_text('fn main = { print "' + literal + '" }\n')
    subprocess.run([BUILD / "export", "--program", path, checked], check=True)
    data = checked.read_bytes()
    assert literal.encode() in compile(data)
    pos = next(i for i in range(8, len(data), 16) if data[i] == 35)
    for length in (-1, 1 << 40):
        bad = bytearray(data)
        struct.pack_into("<q", bad, pos + 8, length)
        compile(bad, "bad literal length")


def scrub(compile):
    path = BUILD / "scrub.in"
    subprocess.run([BUILD / "export", "--program", "lang/test/scrub.g", path], check=True)
    data = path.read_bytes()
    funcs = [8 + i * 16 for i in range(struct.unpack_from("<I", data, 4)[0]) if data[8 + i * 16] == 1]
    assert [data[i + 8] for i in funcs] == [0, 1, 1]
    for offset, value, reason in ((funcs[0] + 8, 1, "bad scrub signature"),
                                  (funcs[1] + 8, 65 * 2, "bad data stack count"),
                                  (funcs[1] + 54, 1, "bad scrub parameter")):
        bad = bytearray(data)
        bad[offset] = value
        compile(bad, reason)
    code = compile(data)
    assert b"cell_scrub_call\0" in code and b"cell_erase\0" in code

    subprocess.run([BUILD / "export", "--program", "tests/compiler/scrub_task.g", path], check=True)
    code = compile(path.read_bytes())
    assert b"app_scrub_call\0" in code and b"cell_erase\0" in code


def records(compile):
    path = BUILD / "records.in"
    subprocess.run([BUILD / "export", "--program", "tests/compiler/records.g", path], check=True)
    data = path.read_bytes()
    # The runtime writes into the tuple. Reject a short result buffer,
    # an integer where an optional handle belongs, or a wrong arity.
    positions = {op[2]: 8 + 16 * j for j, op in enumerate(struct.iter_unpack("<HHHHq", data[8:])) if op[0] == 37}
    for id, offset, value in ((132, 6, data[positions[139] + 6]), (138, 6, 1), (139, 8, 1)):
        bad = bytearray(data)
        bad[positions[id] + offset] = value
        compile(bad, "bad builtin")
    assert compile(data) == compile(data)


def greeting(compile):
    records(compile)
    scrub(compile)
    inline_limits(compile)
    global_limits(compile)
    long_literal(compile)
    mapped_root(compile)
    assets(compile)
    packed(compile)
    digests(compile)
    program_arguments(compile)
    children(compile)
    named(compile)
    codecs(compile)
    holders(compile)
    choices(compile)
    tasks(compile)
    private_stacks(compile)
    tuple_storage(compile)
    handles(compile)
    roots(compile)
    layouts(compile)
    floats(compile)
    path = BUILD / "hello.in"
    subprocess.run([BUILD / "export", "--program", "src", "tests.hello.main", path], check=True)
    data = path.read_bytes()
    # The per-function stacks have independent bounds. A long, malformed
    # stream must not overwrite a checker frame or kill the compiler.
    start = next(i for i in range(8, len(data), 16) if data[i] == 1)
    length, = struct.unpack_from("<H", data, start + 20)
    body = start + 32 + 16 * ((length + 7) // 8)
    for op, ty in ((4, 1), (46, 0)):
        overflow = struct.pack("<HHHHq", op, 1, 0, ty, 0) * 1100
        bad = bytearray(data[:body] + overflow + data[body:])
        struct.pack_into("<I", bad, 4, (len(bad) - 8) // 16)
        compile(bad, "checked stack capacity")
    obj = compile(data)
    assert obj == compile(data)
    (BUILD / "hello.o").write_bytes(obj)
    print("G Hello", len(data), "checked bytes", len(obj), "object bytes")


if __name__ == "__main__":
    subprocess.run(["gmake", BUILD / "export", BUILD / "target.bin"], check=True)
    catalog.prepare()
    programs(greeting)
    hello.main()
    programs(suite.run, batch=True)
