"""N8.2–3. Compare a pinned Source pack and its executable closure."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import re
from pathlib import Path
import struct
import subprocess
import tempfile

import lex
import suite
import syntax
import test


def digest(data):
    return hashlib.sha256(data).digest()


def freeze(tree, name):
    return unpack(subprocess.check_output([test.BUILD / "snapshot", tree, name]))


def source(tree, name, standalone=False):
    """Read the frozen closure without requesting a checked manifest."""
    mode = "--standalone" if standalone else "--source"
    data = subprocess.check_output([test.BUILD / "snapshot", tree, name, mode])
    count, = struct.unpack_from("<I", data)
    end = 4 + 32 * count
    assert 0 < count and end < len(data) and (standalone or count == 1)
    pack = data[end:]
    if count > 1:
        # Overlapping initializer closures can carry the same record.
        pack = lex.unit(*dict.fromkeys(record for _, record in records(pack)))
    return data[4:36], pack, data[36:end]


def unpack(data):
    boot, data = data[:32], data[32:]
    count, = struct.unpack_from("<I", data)
    assets = data[4:4 + 32 * count]
    entries, data = data[4 + 32 * count:].split(b"\0", 1)
    roles, pins, schemas, signatures = {}, {}, {}, {}
    for line in entries.splitlines():
        member, flags, *pin = line.split(maxsplit=2)
        roles[member] = int(flags)
        if pin and pin[0].startswith(b"signature="):
            signatures[member] = pin[0][10:]
        elif pin and pin[0].startswith(b"schema="):
            schemas[member] = bytes.fromhex(pin[0][7:].decode())
        elif pin:
            pins[member] = bytes.fromhex(pin[0].decode())
    bindings, data = data.split(b"\0", 1)
    expected = {}
    for line in bindings.splitlines():
        member, offset, target = line.split()
        expected[member, int(offset)] = target
    return data[:32], data[32:], expected, (boot, assets, roles, pins, schemas, signatures)


def runtime_fixture(text):
    with tempfile.TemporaryDirectory() as tmp:
        tree = Path(tmp)
        (tree / "sys").mkdir()
        (tree / "probe.g").write_text("""fn main = {
  let _ = sourceof sys.runtime.memcmp
  let _ = sourceof sys.runtime.memcpy
  let _ = sourceof sys.runtime.memset
}
""")
        (tree / "sys/runtime.g").write_text(text)
        return freeze(tree, "probe.main")


def fixtures():
    for key, text in (("stock", test.STOCK), ("edited", test.EDITED)):
        yield key, "probe.main", runtime_fixture(text)
    with tempfile.TemporaryDirectory() as tmp:
        tree = Path(tmp)
        (tree / "sys").mkdir()
        (tree / "probe.g").write_text("""fn left = { let _ = sourceof right }
fn right = { let _ = sourceof left }
""")
        yield "cycle", "probe.right", freeze(tree, "probe.right")
        (tree / "lib").mkdir()
        (tree / "probe.g").write_text("fn main = { use lib.data; let _ = sourceof data.value }\n")
        roots = []
        for comment in ("first", "second"):
            (tree / "lib/data.g").write_text(f"-- {comment}\nfn value = 1\n")
            frozen = freeze(tree, "probe.main")
            roots.append(frozen[0])
            yield comment, "probe.main", frozen
        assert roots[0] != roots[1]
        (tree / "probe.g").write_text("""type Memory = rec v int
fn helper int int, cap str, print int, monotime int, m cap Memory = {
  let _ = load int cap int
  let _ = arr 5 int
  let _ = map int m
  let _ = map m
  let _ = print + monotime
  let _ = Memory { int }
}
fn main = { let _ = sourceof helper }
""")
        yield "shadow", "probe.main", freeze(tree, "probe.main")
        (tree / "std").mkdir()
        (tree / "std/atomic.g").write_text("fn load x int -> int = x\n")
        (tree / "probe.g").write_text("""fn helper int int -> int = std.atomic.load int
fn main = { let _ = sourceof helper }
""")
        yield "ordinary", "probe.main", freeze(tree, "probe.main")
        (tree / "std/atomic.g").write_text("""type T = rec v int
fn load bytes str, off int -> T
""")
        (tree / "probe.g").write_text("""fn main = {
  let _ = std.atomic.T { 1 }
  let _ = std.atomic.load int "abcdefgh" 0
}
""")
        yield "declaration", "probe.main", freeze(tree, "probe.main")
        (tree / "lib.g").write_text("fn get n int -> int = n\n")
        for label, source in (
                ("field_call", """fn helper x int = channel (lib.get x)
fn main = { let _ = sourceof helper }"""),
                ("type_call", """fn helper = channel (load cap Memory)
fn main = { let _ = sourceof helper }"""),
                ("signature", """type Box T = rec v T
fn helper = { let _, _ = channel (Box (cap prog cap Memory)) 1 }
fn main = helper ()"""),
                ("count", """fn helper n int = { let _ = arr n cap Memory }
fn main = { let _ = sourceof helper }"""),
                ("count_shadow", """fn helper n int, int int = arr n int
fn main = { let _ = sourceof helper }"""),
                ("not_count", """fn helper n int, x int = arr n x
fn main = { let _ = sourceof helper }"""),
                ("hidden_constructor", """fn cap = 0
fn helper cap int, int int = channel cap int 1
fn main = { let _ = sourceof helper; let _ = sourceof cap }"""),
                ("hidden", """fn int = 0
fn helper int int = arr 1 int
fn main = { let _ = sourceof helper; let _ = sourceof int }""")):
            (tree / "probe.g").write_text(source + "\n")
            yield label, "probe.main", freeze(tree, "probe.main")
        (tree / "load.g").write_text("fn x -> int = 1\nfn y -> int = x ()\n")
        (tree / "probe.g").write_text("""type Local = rec x int
fn helper load Local -> int = load.x
fn main = { let _ = load.y () + helper (Local { 1 }) }
""")
        yield "field", "probe.main", freeze(tree, "probe.main")
        for label, source in (
                ("recursive", "type Job = rec next wchan Job, id int\nfn main rx rchan Job = { }"),
                ("alias_cycle", """type Back = prog Node
type Node = rec back prog Back
fn main x prog prog Node = { }"""),
                ("alias_instance", """type Px = int
type Loop T = rec next wchan Loop int, value T
fn main rx rchan Loop Px = { }"""),
                ("boot_signature", "fn main x prog (fn int) = { }"),
                ("signature_lists", "fn main x prog (fn byte, int -> bool, u16) = { }"),
                ("phantom", "type Handle K = rec id u32\nfn main x Handle (fn int) = { }"),
                ("mutual", """type One = rec next wchan Two, id int
type Two = rec prev rchan One, id int
fn main rx rchan One = { }"""),
                ("specialized", """type Pair A B = rec one A, two B
type Check = rec x Pair byte u32, y Pair u32 byte
fn main rx rchan Check = { }"""),
                ("nested", "type Job = rec x prog cap prog int, y cap prog0\nfn main input Job = { }"),
                ("packed", "type Choice = enum A | B\nfn main x prog packed Choice = { }"),
                ("packed_alias", """type Flag = enum#byte Off#0 | On#1
type Bit = packed Flag
fn main x packed packed Bit = { }"""),
                ("packed_program", """type Flag = enum#byte Off#0 | On#1
type Bit = packed Flag
fn main x prog packed Bit = { }"""),
                ("tags", "type Flag = enum#u64 A#0 | B#0xffffffffffffffff\nfn main x packed Flag = { }"),
                ("tagged", "type Tag = enum#u16 A#4 x int | B#6 y byte | C#0\nfn main rx rchan Tag = { }"),
                ("enum", "type Msg = enum A x int | B y u32 | C\nfn main rx rchan Msg = { }"),
                ("folded", """const BASE int = 3 * (7 - 2)
const DELTA int = -BASE / 4 + -BASE % 4
const N int = (BASE + DELTA) * 2
fn main x arr N byte = { }"""),
                ("bits", """const HIGH byte = 0xff << 5
const N byte = (HIGH >> 4 | 1) ^ (0x44 & 7)
fn main x buffer N byte = { }"""),
                ("wide", """const TOP u64 = 0xffffffffffffffff
const N u64 = TOP / 0x1000000000000000
fn main x arr N u16 = { }"""),
                ("low", """const LOW int = -9223372036854775808
const N int = LOW / -4611686018427387904
fn main x arr N int = { }"""),
                ("scaled", """const pair int = 2
const N int = 3pair
fn main x arr N byte = { }"""),
                ("fraction", """const scale int = 1000
const N int = 2.50scale
fn main x arr N byte = { }"""),
                ("unit_wide", """const scale u64 = 1000000000000000000
const N u64 = 0.000000000000000003scale
fn main x arr N byte = { }"""),
                ("point_count", """type Span = i16
type Position = point Span
const N Position = 3
fn main x arr N byte = { }"""),
                ("unsigned_zero", """const ZERO byte = 0
const N byte = -ZERO + 3
fn main x arr N byte = { }"""),
                ("named_count", """type Size = i16
const N Size = 6 * 7
fn main x arr N byte = { }"""),
                ("counts", """const N int = 32
type Stamp = u64
type Job = rec id Stamp, x arr N byte, y buffer N byte
fn main input Job = { }""")):
            (tree / "probe.g").write_text(source + "\n")
            yield label, "probe.main", freeze(tree, "probe.main")
        (tree / "probe.g").write_text("""type Flag = enum#u32 Off#0 | On#1
type Bit = packed Flag
persist saved packed Bit
fn main = { let _ = saved }
""")
        yield "stored_packed", "probe.main", freeze(tree, "probe.main")
        (tree / "probe.g").write_text("""const scale int = 2
const N int = 3scale
persist saved prog arr N byte
fn main = { let _ = saved }
""")
        yield "stored_scaled", "probe.main", freeze(tree, "probe.main")
        chain = "".join(f"const N{i} int = N{i-1}\n" for i in range(1, 64))
        (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}persist z arr N0 byte
persist a arr N63 byte
fn main = {{ let _ = z; let _ = a }}
""")
        yield "stored_order", "probe.main", freeze(tree, "probe.main")
        (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}persist a arr N63 byte
fn main = {{ let _ = N0; let _ = a }}
""")
        yield "stored_direct", "probe.main", freeze(tree, "probe.main")
        (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}type Large = rec data arr N63 byte
type Saved = prog Large
persist saved Saved
persist small arr N0 byte
fn main = {{ let _ = saved; let _ = small }}
""")
        yield "stored_deferred", "probe.main", freeze(tree, "probe.main")
        # Renaming a declaration leaves the stored shape unchanged.
        # A field name is stored and therefore changes the schema.
        hashes = []
        for record, field in (("Doc", "title"), ("Page", "title"), ("Doc", "name")):
            (tree / "probe.g").write_text(f"""type {record} = rec {field} str, length u32
persist doc {record}
fn main = {{ let _ = doc.length }}
""")
            case = freeze(tree, "probe.main")
            hashes.append(case[3][4][b"probe.doc"])
            yield f"schema_{record}_{field}", "probe.main", case
        assert hashes[0] == hashes[1] != hashes[2]
        (tree / "probe.g").write_text("""type Node = rec value int, next opt link Node
type Job = enum#u32 Idle#0 | Work#33 id u64 | Done#42
type Box T = rec value T
type Mode = enum Off | On value i16
type State = rec items arr 3 Node, task_job Job, title Box str, mode Box Mode
persist first State
persist second State
fn main = { let _ = first; let _ = second }
""")
        yield "schema", "probe.main", freeze(tree, "probe.main")
        # Each constant uses its predecessor twice. Visiting the same
        # declaration again must reuse the result of its first fold.
        chain = "".join(f"const N{i} int = N{i-1} + N{i-1} - 1\n" for i in range(1, 63))
        (tree / "probe.g").write_text(f"const N0 int = 1\n{chain}fn main x arr N62 int = {{ }}\n")
        yield "shared_counts", "probe.main", freeze(tree, "probe.main")
        # Inner completes N2 before Job needs the rest of the chain.
        chain = "".join(f"const N{i} int = N{i-1}\n" for i in range(1, 64))
        (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}type Inner = rec data arr N2 byte
type Job = rec inner Inner, outer arr N63 byte
fn main x Job = {{ }}
""")
        yield "ordered_counts", "probe.main", freeze(tree, "probe.main")
        # A nominal type encountered in the body of an alias waits
        # until its own top-level check.
        (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}type Job = rec data arr N62 byte
type Queue = wchan Job
fn main x Queue = {{ }}
""")
        yield "deferred_counts", "probe.main", freeze(tree, "probe.main")
        (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}type Batch T = rec small arr N1 byte, item T
type Payload = rec data arr N63 byte
type Queue = wchan Batch Payload
fn main x Queue = {{ }}
""")
        yield "deferred_arguments", "probe.main", freeze(tree, "probe.main")
        (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}type Job = rec data arr N63 byte
type Queue = wchan Job
fn main x Queue = {{ let _ = N0 }}
""")
        yield "deferred_body", "probe.main", freeze(tree, "probe.main")
        for label, defs, body in (
                ("boolean", "const READY bool = N0 == 1", "let _ = READY"),
                ("helper", "fn warm = { let _ = N0 }", "warm ()"),
                ("transitive", "fn warm = { let _ = N0 }\nfn later = warm ()", "later ()"),
                ("generic", "fn warm x T = { let _ = N0 }", "warm true"),
                ("global", "global key int = N0", "let _ = key"),
                ("record", "type Warm = rec a arr N0 byte", "let _ = Warm { }")):
            (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}type Job = rec data arr N63 byte
type Queue = wchan Job
{defs}
fn main x Queue = {{ {body} }}
""")
            yield "deferred_body_" + label, "probe.main", freeze(tree, "probe.main")
        (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}global key int = N63
fn warm -> int = N0
fn cold x int = {{ let _ = key }}
fn main = cold (warm ())
""")
        yield "nested_calls", "probe.main", freeze(tree, "probe.main")
        (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}global key int = N63
fn cold x int -> arr N0 byte = arr N0 byte
fn main = {{ let _ = cold key }}
""")
        yield "signature_before_arguments", "probe.main", freeze(tree, "probe.main")
        (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}global key int = N63
fn warm x int -> int = N0
fn cold x int -> int = key
fn main = {{ let _ = warm (cold (warm 1)) }}
""")
        yield "repeated_target", "probe.main", freeze(tree, "probe.main")
        (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}fn child x arr N63 byte = {{ }}
fn main = {{ let _ = prog child }}
""")
        yield "named_signature", "probe.main", freeze(tree, "probe.main")
        # A call needs the signature directly, after main's own
        # declaration has unwound. All 64 constants fit.
        (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}fn take x arr N63 byte -> byte = x[0]
fn main = {{ let _ = take (arr 1 byte) }}
""")
        yield "called_signature", "probe.main", freeze(tree, "probe.main")
        (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}type Job = rec data arr N63 byte
fn main = {{ let _ = sourceof Job; let _ = N0; let _ = Job {{ }} }}
""")
        yield "first_live_use", "probe.main", freeze(tree, "probe.main")
        for constructor in ("arr", "buffer"):
            (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}type Job = rec data arr N63 byte
fn main = {{ let _ = {constructor} N0 Job }}
""")
            yield constructor + "_count_first", "probe.main", freeze(tree, "probe.main")
            (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}type Warm = rec a arr N0 byte
type Job T = rec data arr N63 byte, value T
fn main = {{ let _ = {constructor} 1 (Job Warm) }}
""")
            yield constructor + "_apply_last", "probe.main", freeze(tree, "probe.main")
        (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}global key int = N63
fn touch first (fn int), value int = first value
fn main = touch {{ let _ = key }} N0
""")
        yield "value_before_block", "probe.main", freeze(tree, "probe.main")
        (tree / "prelude.g").write_text("fn printint x int = { }\nfn printflush = { }\n")
        (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}global key int = N63
fn main = {{ print {{ N0 }} key }}
""")
        yield "builtin_block_value", "probe.main", freeze(tree, "probe.main")
        (tree / "prelude.g").write_text("fn printbool x bool = { let _ = probe.N0 }\nfn printflush = { }\n")
        for label, body in (("implicit", 'print "hi"'), ("printed", "helper true"), ("forward", "pass true"),
                            ("both", 'print "hi"; let _ = prog printbool')):
            (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}type Job = rec data arr N63 byte
type Queue = wchan Job
fn helper x T = {{ print x }}
fn pass x T = helper x
fn main x Queue = {{ {body} }}
""")
            yield "deferred_" + label, "probe.main", freeze(tree, "probe.main")
        (tree / "prelude.g").write_text("fn printbool x T = { let _ = probe.N0 }\n"
                                        "fn printint x T = { }\nfn printflush = { }\n")
        for label, pattern, calls in (
                ("order", "let _, y = p", "fn main x Queue = forward 1 true"),
                ("swap", "let _, y = p", "fn main x Queue = { forward true 1; forward 1 true }"),
                ("nested", "let _, z = p; let _, y = z", """fn main x Queue = {
  let a, _ = { { 1, true }, 0 }
  let b, _ = { { 1, 2 }, 0 }
  forward a b
  forward b a
}"""),
                ("sites", "let _, z = p; let _, y = z", """fn swap x T = {
  let t, _ = { { 1, x }, 0 }
  let fixed, _ = { { 1, 0 }, 0 }
  show (pair t fixed)
  show (pair fixed t)
}
fn main x Queue = { swap 1; swap true }""")):
            (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}type Job = rec data arr N63 byte
type Queue = wchan Job
fn pair x A, y B -> A, B = x, y
fn show p T = {{ {pattern}; print y }}
fn relay p T = show p
fn forward a A, b B = relay (pair a b)
{calls}
""")
            yield "forwarded_result_" + label, "probe.main", freeze(tree, "probe.main")
        (tree / "prelude.g").write_text("fn printint x T = probe.show true\n"
                                        "fn printbool x T = { let _ = probe.N0 }\nfn printflush = { }\n")
        (tree / "probe.g").write_text(f"const N0 int = 1\n{chain}type Job = rec data arr N63 byte\n"
                                      "type Queue = wchan Job\nfn show x T = print x\nfn main x Queue = show 1\n")
        yield "printer_reentry", "probe.main", freeze(tree, "probe.main")
        (tree / "prelude.g").write_text("fn printint x T = { let _ = probe.N0 }\nfn printflush = { }\n")
        for label, arms in (("first", "None => 1; Some y => y"), ("last", "Some y => y; None => 1")):
            (tree / "probe.g").write_text(f"const N0 int = 1\n{chain}type Job = rec data arr N63 byte\n"
                                          "type Queue = wchan Job\nfn main x Queue = { let q = Some (loop { }); "
                                          "print (match q { " + arms + " }) }\n")
            yield "match_literal_" + label, "probe.main", freeze(tree, "probe.main")
        for label, printer, functions in (
                ("copy_link", "bool", """type Bag = rec flag opt link bool
fn main x Queue = { let b = Bag { flag = None }; print (copy (try b.flag)) }"""),
                ("copy_link_record", "bool", """type Item = rec flag bool
type Bag = rec value opt link Item
fn main x Queue = { let b = Bag { value = None }; let v = copy (try b.value); print v.flag }"""),
                ("push_slice", "bytes", 'fn main x Queue = { var xs = buffer slice byte; let v = push xs "yes"; print v }'),
                ("push_str", "bytes", 'fn main x Queue = { var xs = buffer str; let v = push xs "yes"; print v }'),
                ("push_fixed", "bytes", "fn main x Queue = { var xs = buffer arr 2 byte; let v = push xs (arr 2 byte); print v }"),
                ("push_index", "uint", 'fn main x Queue = { var xs = buffer slice byte; let v = push xs "yes"; print v[0] }'),
                ("some_unwrap", "bool", """fn show x opt T, y T = print y
fn main x Queue = { if let z = Some (Some (loop { })) then show z true }"""),
                ("some_retry", "bool", """fn pick x opt T, z int -> T = if let y = x then y else loop { }
fn main x Queue = {
  let z = if false then pick (Some (Some (loop { }))) 0 else Some true
  if let y = z then print y
}"""),
                ("some_none", "bytes", """fn wrap x T -> opt T = Some x
fn show x opt T, z T = { if let y = x then { if let v = y then print v } }
fn main x Queue = show (wrap (Some (loop { }))) (if false then None else Some (loop { }))"""),
                ("some_join", "bool", """fn main x Queue = {
  let z = if false then Some (loop { }) else Some true
  if let y = z then print y
}"""),
                ("some_return", "bytes", """fn wrap x T -> opt T = Some x
fn show x opt T, z T = { if let y = x then { if let v = y then print v } }
fn main x Queue = show (wrap (Some (loop { }))) None"""),
                ("some_whole_again", "bytes", """fn show x opt T, z T = { if let y = x then { if let v = y then print v } }
fn main x Queue = show (Some (Some (loop { }))) (loop { })"""),
                ("some_field", "bool", """type Item T = rec a opt T, b T
fn main x Queue = { let v = Item { a = Some (loop { }), b = true }; print v.b }"""),
                ("some_parameters", "bool", """fn relay a A, b B = {
  let z = if false then a else b
  if let v = z then print v
}
fn main x Queue = relay (Some (loop { })) (Some true)"""),
                ("some_shared", "bool", "fn show x opt T, y T = print y\nfn main x Queue = { let z0 = Some (loop { }); "
                 + "".join(f"let z{i+1} = if true then {{ z{i} }} else {{ z{i} }}; " for i in range(16)) + "show z16 true }"),
                ("some_diamond", "bool", "fn show x opt T, y T = print y\nfn main x Queue = { "
                 "let z0 = Some (loop { }); let z1 = Some (loop { }); "
                 + "".join(f"let z{i} = if true then z{i-1} else z{i-2}; " for i in range(2, 25)) + "show z24 true }"),
                ("some_match_shared", "bool", "fn show x opt T, y T = print y\nfn main x Queue = { let z0 = Some (loop { }); "
                 + "".join(f"let z{i+1} = match 1 {{ 0 => z{i}; _ => z{i} }}; " for i in range(16)) + "show z16 true }"),
                ("some_split_shared", "bool", "fn show x opt T, y T = print y\nfn main x Queue = { let z0 = Some (loop { }); "
                 + "".join(f"let z{i+1}, _ = if true then {{ z{i}, 0 }} else {{ z{i}, 0 }}; " for i in range(16)) + "show z16 true }"),
                ("some_shared_field", "bool", "type Item T = rec value T\nfn show x opt T, y T = print y\nfn main x Queue = { let z0 = "
                 + "Item { value = " * 12 + "Some (loop { })" + " }" * 12 + "; "
                 + "".join(f"let z{i+1} = if true then z{i}.value else z{i}.value; " for i in range(12)) + "show z12 true }"),
                ("some_projected_join", "bool", "type Item T = rec a T, b T\nfn show x opt T, y T = print y\n"
                 "fn main x Queue = { let x0 = Some (loop { }); "
                 + "".join(f"let x{i+1} = Item {{ a = x{i}, b = x{i} }}; " for i in range(12)) + "let z0 = x12; "
                 + "".join(f"let z{i+1} = if true then z{i}.a else z{i}.b; " for i in range(12)) + "show z12 true }"),
                ("some_bound_join", "bool", "type Item T = rec a opt T, b T\nfn show x opt T, y T = print y\n"
                 "fn main x Queue = { let x0 = Some (loop { }); "
                 + "".join(f"let x{i+1} = Item {{ a = Some x{i}, b = x{i} }}; " for i in range(12)) + "let z0 = x12; "
                 + "".join(f"let z{i+1} = if let v = z{i}.a then v else z{i}.b; " for i in range(12)) + "show z12 true }"),
                ("some_tuple_join", "bool", "fn show x opt T, z opt T, y T = print y\nfn main x Queue = { let x0 = Some (loop { }); "
                 + "".join(f"let x{i+1}, _ = {{ {{ x{i}, x{i} }}, 0 }}; " for i in range(12)) + "let a0, b0 = x12; "
                 + "".join(f"let a{i+1}, b{i+1} = if true then a{i} else b{i}; " for i in range(11))
                 + "let v = if true then a11 else b11; show v (Some (loop { })) (if true then loop { } else true) }"),
                ("some_tuple_other", "bool", """fn main x Queue = {
  let v, _ = if true then { Some (loop { }), 0 } else { Some true, 0 }
  if let y = v then print y
}"""),
                ("some_long_split", "bool", "fn main x Queue = { "
                 "let a, b = if false then { Some (loop { }), Some (loop { }) } else { Some (loop { }), Some true }; "
                 "let z0 = if false then a else b; "
                 + "".join(f"let z{i+1} = {{ z{i} }}; " for i in range(2100)) + "if let y = z2100 then print y }"),
                ("some_distinct_fields", "bool", """type Item A B = rec a A, b B
fn main x Queue = {
  let pair = Item { a = Some (loop { }), b = Some true }
  let z = if true then pair.a else pair.b
  if let y = z then print y
}"""),
                ("some_whole_nested", "bytes", """fn show x opt T, z int = { if let y = x then { if let v = y then print v } }
fn main x Queue = show (Some (Some (loop { }))) 0"""),
                ("some_array", "bool", """fn show x opt arr 1 T, y T = { if let ys = x then print ys[0] }
fn main x Queue = show (Some (loop { })) true"""),
                ("some_relay", "bool", """fn show x opt T, y T = print y
fn relay x A, y B = show x y
fn main x Queue = { relay (Some (loop { })) 1; relay (Some (loop { })) true }"""),
                ("some_whole", "bytes", """fn show x T = { if let y = x then print y }
fn main x Queue = show (Some (loop { }))"""),
                ("some_local", "bool", """fn show x opt T, y T = print y
fn main x Queue = { let z = Some (loop { }); show z true }"""),
                ("some_generic", "bool", """fn id x T -> T = x
fn show x opt T, y T = print y
fn main x Queue = show (id (Some (loop { }))) true"""),
                ("some_nested", "bool", """fn main x Queue = { let it = true; print ({ if let y = Some ({ it }) then y else false }) }"""),
                ("some_literal", "uint", """fn show x T, y opt T = { if let v = y then print v }
fn main x Queue = show (byte 1) (Some 2)"""),
                ("some_jump", "bool", """fn show x opt T, y T = print y
fn main x Queue = show (Some (loop { })) true"""),
                ("some_outer", "bool", """fn main x Queue = { let it = true; if let y = Some ({ it }) then print y }"""),
                ("later_index", "bool", """fn pair xs arr 1 T -> arr 1 T, int = xs, 0
fn show ys T = print ys[0]
fn relay xs arr 1 T = { let ys, _ = pair xs; show ys }
fn main x Queue = { relay (arr 1 int); relay (arr 1 bool) }"""),
                ("range", "bool", """fn pair xs arr 1 T -> arr 1 T, int = xs, 0
fn show ys T = print ys[0]
fn relay xs arr 1 T = { let ys, _ = pair xs; show ys[0..1] }
fn main x Queue = { relay (arr 1 int); relay (arr 1 bool) }"""),
                ("record_element", "bool", """type Item T = rec flag T
fn pair x T -> int, T = 0, x
fn show ys T = print ys[0].flag
fn relay x T = { let _, ys = pair (arr 1 (Item T)); show ys }
fn main x Queue = { relay 1; relay true }"""),
                ("cap_argument", "bool", """fn show xs arr 1 opt cap prog T = { let ys = arr 1 T; print ys[0] }
fn main x Queue = { show (arr 1 opt cap prog int); show (arr 1 opt cap prog bool) }"""),
                ("bound_element", "bool", """fn pair x T -> int, T = 0, x
fn show ys T = print ys[0]
fn relay x T = { let _, ys = pair (arr 1 T); show ys }
fn main x Queue = relay true"""),
                ("bound_after_jump", "bool", """fn pair x T -> int, T = 0, x
fn show ys T = print ys[0]
fn relay xs arr 1 T, x T = { let _, ys = pair (arr 1 T); show ys }
fn main x Queue = relay (loop { }) true"""),
                ("nested_array", "uint", """fn pair x T -> int, T = 0, x
fn relay xs arr 1 arr 1 T, x T = { let _, y = pair x; print y }
fn main x Queue = relay (arr 1 arr 1 byte) 1"""),
                ("earlier_array", "uint", """fn pair x T -> int, T = 0, x
fn relay xs arr 1 T, x T = { let _, y = pair x; print y }
fn main x Queue = relay (arr 1 byte) 1""")):
            (tree / "prelude.g").write_text(f"fn print{printer} x T = {{ let _ = probe.N0 }}\n"
                                            "fn printint x T = { }\nfn printflush = { }\n")
            (tree / "probe.g").write_text(f"const N0 int = 1\n{chain}type Job = rec data arr N63 byte\n"
                                          f"type Queue = wchan Job\n{functions}\n")
            yield "forwarded_" + label, "probe.main", freeze(tree, "probe.main")
        (tree / "prelude.g").write_text('const PIN str = "' + '1' * 64 + '"\n'
                                        'fn printbool x T = { let _ = binary PIN }\nfn printflush = { }\n')
        for label, source in (
                ("program_argument", """type Box A = rec value A
fn show xs arr 1 Box (prog T) = { let ys = arr 1 T; print ys[0] }
fn main = show (arr 1 (Box (prog bool)))"""),
                ("record", """type Item T = rec flag T
fn pair x Item T -> Item T, int = x, 0
fn show x T = print x.flag
fn relay x Item T = { let y, _ = pair x; show y }
fn main x Item bool = relay x"""),
                ("constructed", """type Item T = rec flag T
fn show x T = print x.flag
fn relay x T = show (Item { flag = x })
fn main = relay true"""),
                ("send", "fn main tx wchan int = print (send tx 1)"),
                ("recv", "fn main rx rchan bool = { if let ok = recv rx then print ok }"),
                ("recv_deep", "type Inner = " + "arr 1 " * 32 + "bool\ntype Outer = " + "arr 1 " * 32 +
                 "Inner\nfn main rx rchan Outer = { if let ys = recv rx then { let x = ys" + "[0]" * 32 +
                 "; print x" + "[0]" * 32 + " } }"),
                ("param_it", "fn show it T = print { it }\nfn main = show true"),
                ("outer_it", "fn main = { var dst = arr 1 byte; let it = randombytes dst; print { it } }"),
                ("random", "fn main = { var dst = arr 1 byte; print (randombytes dst) }"),
                ("push", "fn main = { var xs = buffer bool; let v = push xs true; print v }"),
                ("clone", "fn main rx rchan bool = { let reader = clone rx; for flag in reader { print flag } }"),
                ("pair", """fn pair x A, y B -> A, B = x, y
fn show p T = { let _, z = p; let _, y = z; print y }
fn forward x T = show (pair 1 (pair 2 x))
fn main = forward true"""),
                ("literal", """fn show p T = { let _, y = p; print y }
fn forward x T = { let p, _ = { { 1, x }, 0 }; show p }
fn main = forward true"""),
                ("two", """fn pair x A, y B -> A, B = x, y
fn show p T = { let _, y = p; print y }
fn forward a A, b B = show (pair a b)
fn main = forward 1 true"""),
                ("later", """fn pair x A, y B -> A, B = x, y
fn show p T = { let _, y = p; print y }
fn forward x T = show (pair 1 x)
fn main = forward true"""),
                ("nested", """fn pair xs arr 1 T -> int, arr 1 T = 0, xs
fn show p T = { let _, y = p; print y[0] }
fn forward xs T = show (pair xs)
fn main = forward (arr 1 bool)"""),
                ("second", """fn pair x T -> int, T = 0, x
fn show p T = { let _, y = p; print y }
fn forward x T = show (pair x)
fn main = forward true"""),
                ("array", """fn first xs slice T -> T, int = xs[0], 0
fn relay xs arr 1 T = { let y, _ = first xs; print y }
fn main = relay (arr 1 bool)""")):
            (tree / "probe.g").write_text(source + "\n")
            yield "forwarded_manifest_" + label, "probe.main", freeze(tree, "probe.main")
        (tree / "std/input.g").write_text("fn events -> rchan T\n")
        (tree / "std/display.g").write_text("fn info d cap Display -> opt T\n")
        (tree / "std/mailbox.g").write_text("fn split port cap Mailbox -> wchan T, rchan T\n")
        for label, printer, source in (
                ("array", "bytes", "fn main = { let rx = std.input.events arr 4 byte; for msg in rx { print msg } }"),
                ("index", "uint", "fn main m cap Mailbox = { let _, rx = std.mailbox.split arr byte m; for msg in rx { print msg[0] } }"),
                ("info", "bytes", "fn main d cap Display = { if let report = std.display.info arr 40 byte d then print report }"),
                ("forward", "bool", "fn show xs T = print xs[0]\n"
                                    "fn read x T = { let rx = std.input.events arr 4 T; for msg in rx { show msg } }\nfn main = read true"),
                ("nested", "bool", "type Box T = rec value T\nfn show rx rchan T = { for msg in rx { print msg.value[0] } }\n"
                                   "fn read x T = show (std.input.events (Box (arr 4 T)))\nfn main = read true"),
                ("box", "bool", "type Box T = rec value T\nfn show rx rchan T = { for msg in rx { print msg.value } }\n"
                                "fn read x T = show (std.input.events (Box T))\nfn main = read true"),
                ("relay", "bool", "fn show rx rchan T = { for msg in rx { print msg } }\n"
                                  "fn read x T = show (std.input.events T)\nfn main = read true"),
                ("letter", "bool", "fn read x T = { let rx = std.input.events T; for msg in rx { print msg } }\nfn main = read true")):
            (tree / "prelude.g").write_text('const PIN str = "' + '1' * 64 + '"\n'
                                            f"fn print{printer} x T = {{ let _ = binary PIN }}\nfn printflush = {{ }}\n")
            (tree / "probe.g").write_text(source + "\n")
            yield "device_pin_" + label, "probe.main", freeze(tree, "probe.main")
        # A missing early call leaves the declaration of N0 too deep
        # when the deferred channel payload is finally expanded.
        for label, printer, body in (
                ("random", "bool", "var dst = arr 1 byte; print (randombytes dst)"),
                ("size", "int", "if let m = memcreate 32 then { let size = memsize m; print size }"),
                ("read", "bool", "if let m = memcreate 32 then { var dst = arr 1 byte; print (memread m 0 dst) }"),
                ("write", "bool", 'if let m = memcreate 32 then { print (memwrite m 0 "x") }'),
                ("map", "uint", "if let m = memcreate 32 then { if let data = map m then print data[0] }"),
                ("push_slice", "bytes", 'var xs = buffer slice byte; let v = push xs "yes"; print v'),
                ("push_str", "bytes", 'var xs = buffer str; let v = push xs "yes"; print v'),
                ("hash", "bytes", 'print (sha256 "x")'),
                ("index", "uint", 'let hash = sha256 "x"; print hash[0]'),
                ("encode", "bytes", "let bytes = encode 1; print bytes"),
                ("length", "int", "let bytes = encode 1; print bytes.len")):
            (tree / "prelude.g").write_text(f"fn print{printer} x T = {{ let _ = probe.N0 }}\nfn printflush = {{ }}\n")
            (tree / "probe.g").write_text(f"const N0 int = 1\n{chain}type Job = rec data arr N63 byte\n"
                                          f"type Queue = wchan Job\nfn main x Queue = {{ {body} }}\n")
            yield "builtin_result_" + label, "probe.main", freeze(tree, "probe.main")
        for label, printer, body in (
                ("composite", "uint", 'if let v = decode arr 2 byte "xx" then print v[0]'),
                ("nested", "uint", "if let m = memcreate 32 then { if let v = map arr 4 byte m then print v[0][0] }"),
                ("letter", "uint", "show (byte 0)"),
                ("relay_rx", "bool", "relay 1; relay true"),
                ("relay_pair", "bool", "show (channel int 1); show (channel bool 1)"),
                ("source_letter", "bytes", "relay (sourceof draft)"),
                ("binary_letter", "bytes", "relay (binary PIN)"),
                ("hash_letter", "bytes", 'relay (sha256 "x")'),
                ("slice_letter", "uint", 'relay "a"'),
                ("relay_map", "uint", "relay 1; relay (byte 1)"),
                ("input", "bool", "let rx = std.input.events bool; for flag in rx { print flag }"),
                ("optional", "bool", 'print (try try decode opt bool "x")'),
                ("channel_pair", "bool", "let _, outer = channel rchan bool 1; for inner in outer { for v in inner { print v } }"),
                ("local_recv", "bool", "let _, rx = channel bool 1; print (try recv rx)"),
                ("record_size", "int", 'let size, _ = recordgrant "key"; print size'),
                ("record_digest", "bytes", 'let _, digest = recordhash "key" 0 1; print digest'),
                ("record_hash_letter", "bytes", 'let _, v = recordhash "key" 0 1; relay v'),
                ("record_map_letter", "uint", 'let size, grant = recordgrant "key"; let _, v = recordmap (try grant) size; relay v'),
                ("record_byte", "uint", 'let size, grant = recordgrant "key"; let _, data = recordmap (try grant) size; print data[0]'),
                ("channel", "bool", "let _, rx = channel bool 1; for v in rx { print v }"),
                ("load", "uint", 'print (load u32 "abcd" 0)'),
                ("local", "float", 'let v = load f32 "abcd" 0; print v'),
                ("try", "bool", 'print (try decode bool "x")'),
                ("some", "bool", 'if let v = decode bool "x" then print v'),
                ("map", "uint", "if let m = memcreate 32 then { if let v = map u32 m then print v[0] }"),
                ("alias", "uint", "if let m = memcreate 32 then { let v = map Bytes m; print v[0] }"),
                ("slice", "uint", "if let m = memcreate 32 then { let v = map slice byte m; print v[0] }")):
            (tree / "prelude.g").write_text(f"fn print{printer} x T = {{ let _ = probe.N0 }}\nfn printflush = {{ }}\n")
            (tree / "probe.g").write_text(f"const N0 int = 1\n{chain}type Job = rec data arr N63 byte\n"
                                          f"type Queue = wchan Job\ntype Bytes = slice byte\nfn main x Queue = {{ {body} }}\n")
            if label == "letter":
                with (tree / "probe.g").open("a") as out:
                    out.write('fn show x T = { let _ = x; print (load T "abcdefgh" 0) }\n')
            if label.startswith("relay_"):
                with (tree / "prelude.g").open("a") as out:
                    out.write("fn printint x T = { }\n")
            if label == "relay_rx":
                with (tree / "probe.g").open("a") as out:
                    out.write('fn show rx rchan T = { for v in rx { print v } }\n'
                              'fn relay x T = { let _ = x; let _, rx = channel T 1; show rx }\n')
            if label == "relay_pair":
                with (tree / "probe.g").open("a") as out:
                    out.write("fn show p T = { let _, rx = p; for v in rx { print v } }\n")
            if label == "source_letter":
                with (tree / "probe.g").open("a") as out:
                    out.write("fn draft = { }\n")
            if label == "binary_letter":
                with (tree / "probe.g").open("a") as out:
                    out.write('const PIN str = "' + "1" * 64 + '"\n')
            if label in ("record_hash_letter", "hash_letter", "source_letter", "binary_letter"):
                with (tree / "probe.g").open("a") as out:
                    out.write('fn relay x T = { let _ = x; if let m = memcreate 32 then { if let v = map T m then print v[0] } }\n')
            if label in ("slice_letter", "record_map_letter"):
                with (tree / "probe.g").open("a") as out:
                    out.write('fn relay x T = { let _ = x; if let m = memcreate 32 then { let v = map T m; print v[0] } }\n')
            if label == "relay_map":
                with (tree / "probe.g").open("a") as out:
                    out.write('fn show xs view T = { print xs[0] }\n'
                              'fn relay x T = { let _ = x; if let m = memcreate 32 then { if let v = map T m then show v } }\n')
            yield "typed_result_" + label, "probe.main", freeze(tree, "probe.main")
        for label, printer, body in (
                ("wait", "bytes", "let a = spawn coro work (arr 4 byte); print (wait a)"),
                ("relay", "int", "let a = relay (spawn coro work (arr 1 bool)); let vals = try await a; print vals.len"),
                ("unit", "bool", "let a = spawn coro nop (); print (await a)"),
                ("cell", "int", "let a = try spawn cell nop; print (try await a)"),
                ("generic", "uint", "let a = spawn coro work (byte 1); print (try await a)"),
                ("first", "bool", "let ok, _ = await a, b; print ok"),
                ("second", "int", "let _, n = await a, b; print (try n)")):
            if label in ("first", "second"):
                body = "let a = spawn coro nop; let b = spawn coro work 1; " + body
            (tree / "prelude.g").write_text(f"fn print{printer} x T = {{ let _ = probe.N0 }}\nfn printflush = {{ }}\n")
            (tree / "probe.g").write_text(f"const N0 int = 1\n{chain}type Job = rec data arr N63 byte\n"
                                          "type Queue = wchan Job\nfn nop = { }\nfn work x T -> T = x\n"
                                          "fn wait t task T -> T = try await t\nfn relay t task T -> task T = t\n"
                                          f"fn main x Queue = {{ {body} }}\n")
            yield "await_print_" + label, "probe.main", freeze(tree, "probe.main")
        for kind in ("coro", "cell"):
            (tree / "probe.g").write_text(f"const N0 int = 1\n{chain}global key int = N63\n"
                                          "fn work = { let _ = N0 }\nfn cold = { let _ = key }\n"
                                          f"fn main = {{ let _ = spawn {kind} work; cold () }}\n")
            yield "bare_" + kind, "probe.main", freeze(tree, "probe.main")
        (tree / "prelude.g").write_text("fn printbool x T = { let _ = probe.N0 }\nfn printflush = { }\n")
        for label, payload, body in (
                ("copy", "bool", "let h = try openobj doc.child; print (copy (objref h))"),
                ("if", "bool", "if let h = openobj doc.child then print (copy (objref h))"),
                ("field", "Child", "let h = try openobj doc.child; print (objref h).flag"),
                ("generic", "Child", "let h = try openobj doc.child; print (payload h).flag"),
                ("index", "arr 3 bool", "let h = try openobj doc.child; print (objref h)[0]")):
            (tree / "probe.g").write_text(f"const N0 int = 1\n{chain}type Job = rec data arr N63 byte\n"
                                          "type Queue = wchan Job\ntype Child = rec flag bool\n"
                                          "fn payload h opened T -> T = copy (objref h)\n"
                                          f"type Doc = rec child obj {payload}\npersist doc Doc\n"
                                          f"fn main x Queue = {{ {body} }}\n")
            yield "object_print_" + label, "probe.main", freeze(tree, "probe.main")
        for label, params, args in (("first", "x T", "true"), ("second", "a int, x T", "1 true")):
            (tree / "probe.g").write_text(f"const N0 int = 1\n{chain}type Job = rec data arr N63 byte\n"
                                          "type Queue = wchan Job\npersist doc int\n"
                                          f"fn work {params} = {{ let _ = doc; print x }}\n"
                                          f'fn main x Queue = {{ let _ = spawn cell work "worker" {args} }}\n')
            yield "named_cell_" + label, "probe.main", freeze(tree, "probe.main")
        for label, printers, calls in (
                ("fifo", "fn printbool x bool = { let _ = probe.N0 }\nfn printint x int = { let _ = probe.key }",
                 "fn helper x T = { print x }\nfn main = { helper true; helper 1 }"),
                ("between", "fn printbool x bool = { }\nfn printint x int = { let _ = probe.key }",
                 "fn warm = { let _ = N0 }\nfn helper x T = { print x }\nfn main = { helper true; warm (); helper 1 }"),
                ("helper", "fn printbool x bool = { let _ = probe.key }",
                 "fn warm = { let _ = N0 }\nfn helper x T = { warm (); print x }\nfn main = { helper true }")):
            (tree / "prelude.g").write_text(printers + "\nfn printflush = { }\n")
            (tree / "probe.g").write_text(f"const N0 int = 1\n{chain}global key int = N63\n{calls}\n")
            yield "printer_order_" + label, "probe.main", freeze(tree, "probe.main")
        (tree / "prelude.g").write_bytes(Path("src/prelude.g").read_bytes())
        # SQueue is a sibling of Inner. Breadth-first resolution reaches
        # its payload before the payload of Inner's field.
        (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}type Small = rec data arr N0 byte
type Large = rec data arr N63 byte
type SQueue = wchan Small
type LQueue = wchan Large
type Inner = rec q LQueue
type Job = rec nested Inner, first SQueue
fn main x Job = {{ }}
""")
        yield "deferred_siblings", "probe.main", freeze(tree, "probe.main")
        (tree / "children.g").write_text("""const PRIVATE str = blob "954LZE3rXnobopspvAqD9N8rYtGC9pDpbXmUU3UqXRuc"
const PIN str = "1234567812345678123456781234567812345678123456781234567812345678"
fn child = { let _ = PRIVATE; let _ = binary PIN }
fn draft = { let _ = prog child; let _ = binary PIN }
""")
        (tree / "probe.g").write_text("""const SECOND str = blob "54fYw8DMqkmLPUnQJDFWVdVVHTcdmhk1Myu81Kh6cn6K"
const FIRST str = blob "2ETuiwvua3swKgv5od7jTL1q4nsZQdNhk7CgfwhY9vZ5"
const SAME str = blob "54fYw8DMqkmLPUnQJDFWVdVVHTcdmhk1Myu81Kh6cn6K"
fn helper = { let _ = SECOND; let _ = FIRST; let _ = SAME; let _ = prog children.child }
fn main = { helper (); let _ = sourceof children.draft }
fn both = { let _ = prog children.child; children.child () }
fn draft = { let _ = sourceof children.draft }
fn received p cap prog0 = drop p
global target prog0 = prog children.child
fn indirect = { let _ = spawn prog target () }
fn direct = { let _ = spawn prog children.child () }
fn invalid = { let _ = binary { let x = 0; x } }
fn unchecked = { let _ = sourceof invalid }
""")
        for entry in ("main", "both", "draft", "received", "indirect", "direct", "unchecked"):
            name = "probe." + entry
            yield "reach_" + entry, name, freeze(tree, name)
        variants = " | ".join(f"V{i}" for i in range(256))
        (tree / "probe.g").write_text(f"type Choice = enum {variants}\nfn main x Choice = {{ }}\n")
        yield "variants", "probe.main", freeze(tree, "probe.main")
        # The unused argument would expand to more than 524288 field
        # edges. Handle's boot graph has just the edge to its u32.
        batch = ", ".join(f"f{i} int" for i in range(1, 257))
        huge = ", ".join(f"x{i} Batch (arr {i} T)" for i in range(1, 257))
        many = ", ".join(f"y{i} Huge (arr {i} byte)" for i in range(1, 9))
        large = f"""type Handle K = rec id u32
type Batch T = rec {batch}
type Huge T = rec {huge}
type Many = rec {many}
"""
        (tree / "probe.g").write_text(large + "fn main h Handle Many = { }\n")
        yield "unused", "probe.main", freeze(tree, "probe.main")
        # The stored Program identity is independent of the argument
        # graph, even when expanding that graph would exceed the budget.
        (tree / "probe.g").write_text(large + "persist saved prog Many\nfn main = { let _ = saved }\n")
        yield "saved", "probe.main", freeze(tree, "probe.main")
        # 128 records and 128 program signatures form a single boot
        # component with two pairs of structurally equivalent classes.
        fields = ", ".join(f"x{i} prog R{i}" for i in range(127))
        back = "".join(f"type R{i} = rec back prog All\n" for i in range(127))
        (tree / "probe.g").write_text(f"type All = rec {fields}\n{back}fn main rx rchan All = {{ }}\n")
        yield "large", "probe.main", freeze(tree, "probe.main")
        (tree / "prelude.g").write_text("""const PIN str = "1234567812345678123456781234567812345678123456781234567812345678"
fn printbool x T = { let _ = binary PIN }
type Count = u32
const POS str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const NEG str = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const BYTES str = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
fn printbytes x T = { let _ = binary BYTES }
fn printint x T = { let _ = binary NEG }
fn printuint x T = { let _ = binary POS }
fn printflush = { }
""")
        (tree / "probe.g").write_text("""fn main = { print "hi" }
fn call = { print "hi"; later () }
fn later = printbool true
fn literal = { print true }
fn local = { let b = true; print b }
fn compare = { print (1 < 2) }
fn other = { print 5 }
type Flag = bool
global enabled Flag
fn flag = { print enabled }
type Box = rec on bool
fn field x Box = { print x.on }
fn index x arr 3 bool = { print x[1] }
fn count x arr 3 bool = { print x.len }
fn sum x u32 = { print (1 + x) }
fn reverse x u32 = { print (x + 1) }
fn matched = { print (match 1 { 1 => false; _ => true }) }
fn branch = { let x = if true then { false } else { true }; print x }
fn neither x bool = print (if x then return else return)
fn stop x bool = loop { print (if x then break else true); break }
fn skip x bool = loop { print (if x then continue else true); break }
fn spin x bool = print (if x then loop { continue } else true)
fn jumps x bool = loop { print (if x then break else continue) }
fn some_jump x opt bool = loop { print (match x { None => break; Some y => y }); break }
fn send_jump x wchan int = loop { print (select { default => break; send x 1 ok => ok }); break }
fn via_jump x opt bool = loop { helper (match x { None => break; Some y => y }); break }
fn hint_jump x u32 = loop { print (match x { 1 => 1; 2 => break; _ => x }); break }
fn literal_jump x u32 = loop { print (match x { 1 => 1; _ => break }); break }
type Switch T = enum Disabled | Enabled on T
fn tag_jump x Switch bool = loop { print (match x { Disabled => break; Enabled y => y }); break }
type Packet = rec field packed Switch bool
fn tag_packed = packed_value (Packet { Enabled { true } })
fn packed_value x Packet = loop { print (match x.field { Disabled => break; Enabled y => y }); break }
type Envelope A = rec field Switch A
fn envelope x Envelope bool = loop { print (match x.field { Disabled => break; Enabled y => y }); break }
type Item T = rec v T
type Pair T = rec a Item bool, b Item int, marker T
fn display x T = print x.v
fn both p T = { display p.a; display p.b }
fn distinct p Pair int = both p
type Event T = enum Off | On b Item T | Rows b Item (arr 1 T) | Nested b Item (Item T) | Items b arr 1 (Item T)
fn rows = { let x = Rows { Item { arr 1 bool } }; loop { print (match x { Rows y => y.v[0]; _ => break }); break } }
fn nested_items = { let x = Nested { Item { Item { true } } }; loop { print (match x { Nested y => y.v.v; _ => break }); break } }
fn items = { let x = Items { arr 1 (Item bool) }; loop { print (match x { Items y => y[0].v; _ => break }); break } }
fn event x Event bool = loop { print (match x { On y => y.v; _ => break }); break }
fn local_event = { let x = On { Item { true } }; loop { print (match x { On y => y.v; _ => break }); break } }
type Flagged T = enum Empty | Flags bits arr 1 T | Other values arr 1 T
fn other_tag c bool = {
  let x = if c then Other { arr 1 bool } else Flags { arr 1 bool }
  loop { print (match x { Flags ys => ys[0]; _ => break }); break }
}
fn tag_array = { let x = Flags { arr 1 bool }; loop { print (match x { Flags ys => ys[0]; _ => break }); break } }
fn tag_local = { let x = Enabled { true }; loop { print (match x { Disabled => break; Enabled y => y }); break } }
fn tag_named = { let x = Enabled { on = true }; loop { print (match x { Disabled => break; Enabled y => y }); break } }
fn matched_jump x int = loop { print (match x { 1 => break; _ => true }); break }
fn selected_jump x rchan int = loop { print (select { recv x _ => continue; default => true }); break }
fn match_arg x int = loop { second (match x { 1 => break; _ => continue }) true }
fn fallthrough x bool = print (if x then { if x then return else return } else true)
fn hint x u32 = print (if true then 1 else x)
fn option = { if let v = Some true then print v }
fn pair -> bool, int = false, 0
fn split = { let a, b = pair (); print a b }
fn identity x T -> T = x
fn result = { print (identity true) }
fn helper x T = { print x }
fn generic = { helper true; helper 1 }
fn second x T, y T = { print y }
fn repeat x u32 = { second x 1 }
fn first x T, y T = print x
fn choose x T, y T -> T = y
fn first_jump x bool = loop { first (if x then break else continue) true }
fn second_jump = second (loop { continue }) true
fn result_jump x bool = loop { print (choose (if x then break else continue) true) }
fn alias x T = { let local = x; print local }
fn copied = { alias true }
fn pass x T = { helper x }
fn forwarded = { pass true }
type Wrap T = rec on T
type Outer T = rec extra T, fixed Wrap u32
fn concrete_nested = { let x = Outer { true, Wrap { 1 } }; print x.fixed.on }
fn projected x Wrap bool = { print x.on }
fn via x Wrap bool = projected x
fn length x T = { print x.len }
fn generic_size = length "hi"
fn inspect x T = { print x.on }
fn generic_field x Box = inspect x
fn element x T = { print x[0] x.len }
fn generic_index x arr 2 bool = element x
fn show x T = { helper x.len; helper x[0] }
fn forwarded_index xs arr 1 bool = { show xs }
fn wrapped = { let x = Wrap { true }; print x.on }
fn wrapped_named = { let x = Wrap { on = true }; print x.on }
type Data T = rec first T, next T, n u32
fn init_jump = { let x = Data { first = loop { continue }, next = true }; print x.next }
fn field_jump = { let x = Data { loop { continue }, true, 0 }; print x.first }
fn omitted = { let x = Data { first = true }; print x.next x.n }
fn declared = { let x = Data { true, false, 1 }; print x.n }
fn inferred a u32 = { let x = Data { first = a, next = 1, n = 2 }; print x.next }
fn draft = { print "hi"; let _ = sourceof generic }
fn boxed = { let x = Box { true }; print x.on }
fn optional x opt bool = { if let b = x then print b }
fn saved = { let x = if true then { let t = true; t } else { false }; print x }
fn scoped = { let x = if true then { let n = 1; let t = n == 1; t } else { false }; let other = 1; print x; let _ = other }
fn size = { let a = arr 1 bool; print a.len }
const N int = 2
fn named_size = { let a = arr N bool; print a[0] }
fn sliced x arr 3 byte = { print x[0..1] }
fn each xs arr 3 bool = { for x in xs { print x } }
fn item xs arr 3 bool = { print xs[0..1][0] }
fn same x Count -> Count = x
fn contextual = { print (same 1) }
fn counter = { let hz = cpuHz (); print hz }
fn tick = helper (monotime ())
""")
        for entry in ("main", "call", "literal", "local", "compare", "other", "flag",
                      "field", "index", "count", "sum", "reverse", "matched", "branch", "neither",
                      "stop", "skip", "spin", "jumps", "some_jump", "send_jump", "tag_jump",
                      "tag_local", "tag_named", "tag_packed", "tag_array",
                      "envelope", "event", "local_event", "other_tag", "distinct",
                      "rows", "nested_items", "items",
                      "via_jump", "hint_jump", "literal_jump", "matched_jump", "selected_jump", "match_arg",
                      "fallthrough", "hint", "option",
                      "split", "result", "generic", "repeat", "first_jump", "second_jump", "result_jump",
                      "copied", "forwarded", "projected", "concrete_nested",
                      "via", "generic_size", "generic_field", "generic_index",
                      "forwarded_index", "wrapped", "wrapped_named", "init_jump", "field_jump", "omitted", "declared", "inferred",
                      "draft", "boxed", "optional", "saved", "scoped",
                      "size", "named_size", "sliced", "each", "item", "contextual", "counter", "tick"):
            name = "probe." + entry
            yield "printer_" + entry, name, freeze(tree, name)
        # Following bindings can cross more conditionals than syntax can nest.
        branches = "".join(f"  let a{i} = if true then a{i-1} else false\n" for i in range(1, 66))
        (tree / "probe.g").write_text("fn main a0 bool = {\n" + branches + "  print a65\n}\n")
        yield "branch_chain", "probe.main", freeze(tree, "probe.main")
        forwarders = "".join(f"fn f{i} x T = {{ f{i+1} x; f{i+1} x }}\n" for i in range(35))
        (tree / "probe.g").write_text(forwarders + "fn f35 x T = print x\nfn main = f0 true\n")
        yield "shared_forward", "probe.main", freeze(tree, "probe.main")
        forwarders = "".join(f"fn f{i} x T = {{ f{i+1} (left x); f{i+1} (right x) }}\n" for i in range(24))
        (tree / "probe.g").write_text("fn left xs arr 1 T -> arr 1 T = xs\nfn right xs arr 1 T -> arr 1 T = xs\n"
                                      + forwarders + "fn f24 x T = print x[0]\nfn main = f0 (arr 1 bool)\n")
        yield "shared_elements", "probe.main", freeze(tree, "probe.main")
        forwarders = "".join(f"fn f{i} x T = {{ let a, _ = {{ {{ x, arr 1 prog0 }}, 0 }}; "
                             f"let b, _ = {{ {{ x, arr 1 prog0 }}, 0 }}; f{i+1} a; f{i+1} b }}\n" for i in range(16))
        (tree / "probe.g").write_text(forwarders + "fn f16 x T = { }\nfn main = f0 true\n")
        yield "shared_programs", "probe.main", freeze(tree, "probe.main")
        for element in ("opt bool", "prog int", "opt cap Memory"):
            source = "".join(f"fn f{i} x T = {{ if true then {{ let a, _ = {{ {{ x, arr 1 {element} }}, 0 }}; f{i+1} a }} "
                             f"else {{ let b, _ = {{ {{ x, arr 1 {element} }}, 0 }}; f{i+1} b }} }}\n" for i in range(16))
            (tree / "probe.g").write_text(source + "fn f16 x T = { let _, a = x; print a.len }\nfn main = f0 true\n")
            yield "shared_" + element, "probe.main", freeze(tree, "probe.main")
        forwarders = "".join(f"fn f{i} x T = {{ let a = Box {{ Wrap {{ Item {{ x }} }} }}; let b = Box {{ Wrap {{ Item {{ x }} }} }}; "
                             f"f{i+1} a.mid.child; f{i+1} b.mid.child }}\n" for i in range(16))
        for label, body in (("unused", "{ }"), ("read", "print x" + ".flag" * 16)):
            (tree / "probe.g").write_text("type Item T = rec flag T\ntype Wrap T = rec child Item T\ntype Box T = rec mid Wrap T\n"
                                          + forwarders + f"fn f16 x T = {body}\nfn main = f0 true\n")
            yield "shared_child_" + label, "probe.main", freeze(tree, "probe.main")
        forwarders = "".join(f"fn f{i} x T = {{ f{i+1} (Item {{ x }}); f{i+1} (Item {{ flag = x }}) }}\n"
                             for i in range(16))
        (tree / "probe.g").write_text("type Item T = rec flag T\n" + forwarders
                                      + "fn f16 x T = print x" + ".flag" * 16 + "\nfn main = f0 true\n")
        yield "shared_constructions", "probe.main", freeze(tree, "probe.main")
        for label, definitions, left, right, end in (
                ("strings", 'fn left x T -> T, str = x, ""\nfn right x U -> U, str = x, ""',
                 "left", "right", "{ let _, y = x; print y }"),
                ("results", "fn pair x T -> T, int = x, 0", "pair", "pair", "{ let _, y = x; print y }"),
                ("records", "type Item T = rec flag T\nfn left x T -> Item T = Item { x }\n"
                            "fn right x U -> Item U = Item { x }", "left", "right", "print x" + ".flag" * 16)):
            forwarders = "".join(f"fn f{i} x T = {{ f{i+1} ({left} x); f{i+1} ({right} x) }}\n" for i in range(16))
            (tree / "probe.g").write_text(definitions + "\n" + forwarders + f"fn f16 x T = {end}\nfn main = f0 true\n")
            yield "shared_" + label, "probe.main", freeze(tree, "probe.main")
        forwarders = "".join(f"fn f{i} x T = {{ f{i+1} x[0]; f{i+1} x[0] }}\n" for i in range(35))
        (tree / "probe.g").write_text(forwarders + "fn f35 x T = print x\nfn main xs " + "arr 1 " * 35 + "bool = f0 xs\n")
        yield "shared_projection", "probe.main", freeze(tree, "probe.main")
        # A terminal value cannot distinguish two paths by syntax alone.
        for label, left, right in (("digest", "sourceof draft", "binary PIN"),
                                   ("program", "prog draft", "prog second"),
                                   ("typed_program", "prog first", "prog other")):
            forwarders = "".join(f"fn f{i} x T = {{ let a, _ = {{ {{ x, {left}, true }}, 0 }}; "
                                 f"let b, _ = {{ {{ x, {right}, true }}, 0 }}; f{i+1} a; f{i+1} b }}\n" for i in range(16))
            (tree / "probe.g").write_text('const PIN str = "' + "1" * 64 + '"\nfn draft = { }\nfn second = { }\n'
                                          "fn first x bool = { }\nfn other x bool = { }\n" + forwarders
                                          + "fn f16 x T = { let _, _, y = x; print y }\nfn main = f0 true\n")
            yield "shared_terminal_" + label, "probe.main", freeze(tree, "probe.main")
        # Sharing a subtuple does not change its type. Selecting a
        # concrete field drops the other fields' type arguments.
        forwarders = "".join(f"fn f{i} x T = {{ let z, _ = {{ {{ true, true }}, 0 }}; let w, _ = {{ {{ true, true }}, 0 }}; "
                             f"let a, _ = {{ {{ x, z, z }}, 0 }}; let b, _ = {{ {{ x, z, w }}, 0 }}; f{i+1} a; f{i+1} b }}\n"
                             for i in range(16))
        (tree / "probe.g").write_text(forwarders + "fn f16 x T = { let _, y, _ = x; let v, _ = y; print v }\nfn main = f0 true\n")
        yield "shared_subtuple", "probe.main", freeze(tree, "probe.main")
        forwarders = "".join(f"fn f{i} x T = {{ let a = Wrap {{ Fixed {{ true }}, x }}; let b = Wrap {{ Fixed {{ true }}, Item {{ x }} }}; "
                             f"f{i+1} a.fixed; f{i+1} b.fixed }}\n" for i in range(16))
        (tree / "probe.g").write_text("type Fixed = rec flag bool\ntype Item T = rec val T\ntype Wrap T = rec fixed Fixed, value T\n"
                                      + forwarders + "fn f16 x T = print x.flag\nfn main = f0 true\n")
        yield "shared_fixed", "probe.main", freeze(tree, "probe.main")
        # Distinct syntax sites forward the same application on both sides.
        # Concrete fields replace the enclosing argument in either branch.
        for label, left, right, value in (
                ("applications", "T", "T", "x.v"),
                ("wrapped", "(arr 1 T)", "(arr 1 T)", "x.v" + "[0]" * 18),
                ("concrete", "bool", "byte", "x.v")):
            forwarders = "".join(f"type R{i} T = rec a R{i+1} {left}, b R{i+1} {right}\n"
                                 f"fn f{i} x T = {{ f{i+1} x.a; f{i+1} x.b }}\n" for i in range(18))
            (tree / "probe.g").write_text(forwarders + f"type R18 T = rec v T\nfn f18 x T = print {value}\n"
                                         "fn main x R0 bool = f0 x\n")
            yield "shared_" + label, "probe.main", freeze(tree, "probe.main")
        forwarders = "".join(f"type R{i} T = rec a R{i+1} (Trio T T T), b R{i+1} (Trio T T T)\n"
                             f"fn f{i} x T = {{ f{i+1} x.a; f{i+1} x.b }}\n" for i in range(18))
        (tree / "probe.g").write_text("type Trio A B C = rec value bool\n" + forwarders
                                     + "type R18 T = rec v bool\nfn f18 x T = print x.v\nfn main x R0 bool = f0 x\n")
        yield "shared_repeat", "probe.main", freeze(tree, "probe.main")
        # Only two argument lists survive each layer, even when
        # one letter stays live or the two trade places.
        for label, left, right in (("mixed", "T bool", "T byte"), ("swap", "T U", "U T")):
            forwarders = "".join(f"type R{i} T U = rec a R{i+1} {left}, b R{i+1} {right}\n"
                                 f"fn f{i} x T = {{ f{i+1} x.a; f{i+1} x.b }}\n" for i in range(18))
            (tree / "probe.g").write_text(forwarders + "type R18 T U = rec v U\nfn f18 x T = print x.v\n"
                                         "fn main x R0 bool byte = f0 x\n")
            yield "shared_" + label, "probe.main", freeze(tree, "probe.main")
        forwarders = "".join(f"type R{i} = rec v R{i+1}\n" for i in range(34)) + "type R34 = rec v bool\n"
        forwarders += "".join(f"fn f{i} x T = {{ a{i} x.v; b{i} x.v }}\nfn a{i} x T = f{i+1} x\n"
                         f"fn b{i} x T = f{i+1} x\n" for i in range(35))
        (tree / "probe.g").write_text(forwarders + "fn f35 x T = print x\nfn main x R0 = f0 x\n")
        yield "shared_across_helpers", "probe.main", freeze(tree, "probe.main")
        forwarders = "".join(f"fn f{i} x T, y U = {{ f{i+1} x true; f{i+1} true y }}\n" for i in range(35))
        (tree / "probe.g").write_text(forwarders + "fn f35 x T, y U = { }\nfn main = f0 true true\n")
        yield "shared_replay", "probe.main", freeze(tree, "probe.main")
        # Each parameter has sixteen possible origins, but all the
        # arrays have one type. Never enumerate their Cartesian product.
        params = "a A, b B, c C, d D, e E"
        layers = []
        for i in range(5):
            args = list("abcde")
            args[i] = "(arr 1 bool)"
            calls = "; ".join([f"f{i+1} " + " ".join(args)] * 16)
            layers.append(f"fn f{i} {params} = {{ {calls} }}")
        layers.append(f"fn f5 {params} = {{ print a[0] e[0] }}")
        layers.append("fn main = f0" + " (arr 1 bool)" * 5)
        (tree / "probe.g").write_text("\n".join(layers) + "\n")
        yield "independent_arguments", "probe.main", freeze(tree, "probe.main")
        # More than lex.MAX call/print pairs, but only one printer.
        prints = "; ".join(["print x"] * 1536)
        calls = "; ".join(["helper true"] * 1537)
        (tree / "probe.g").write_text(f"""fn helper x T = {{ {prints} }}
fn main = {{ {calls} }}
fn draft = {{ let _ = sourceof main }}
""")
        for entry in ("main", "draft"):
            name = "probe." + entry
            yield "repeat_" + entry, name, freeze(tree, name)
        (tree / "probe.g").write_text("""fn child = { }
fn main = { print "hi" }
fn named = { print "hi"; let _ = prog child }
""")
        (tree / "prelude.g").write_text("""fn printflush = { }
fn draft x int, y int = { }
fn printbool x T = { let _ = prog draft }
""")
        yield "deferred_entry", "probe.main", freeze(tree, "probe.main")
        for i, expr in enumerate(("prog PIN", "prog (PIN + 1)", "sourceof (PIN + 1)", "prog (sourceof draft)",
                                  "prog (prog draft)", "prog (prog PIN)", "prog draft")):
            (tree / "prelude.g").write_text(f"""const PIN int = 3
type Span = int
type Position = point Span
type Box T = rec value T
fn draft p Box Position = {{ }}
fn printbool x T = {{ let _ = {expr} }}
""")
            for entry in ("main", "named"):
                name = "probe." + entry
                yield f"deferred_{i}_{entry}", name, freeze(tree, name)
        (tree / "prelude.g").write_text(f"""const N0 int = 1
{chain}fn warm = {{ let _ = N0 }}
fn draft x arr N63 byte = {{ }}
fn printbool x T = {{ let _ = prog draft }}
""")
        (tree / "probe.g").write_text('fn main = { let _ = prog warm; print "hi" }\n')
        yield "deferred_signature", "probe.main", freeze(tree, "probe.main")
        (tree / "prelude.g").write_text(f"""const N0 int = 1
{chain}type Data = arr N63 byte
fn draft x Data = {{ }}
fn printbool x T = {{ let _ = prog draft }}
""")
        (tree / "probe.g").write_text('fn main = { let _ = N1; print "hi" }\n')
        case = freeze(tree, "probe.main")
        assert case[3][2][b"draft"] == 2 and b"draft" not in case[3][5]
        yield "unchecked_signature", "probe.main", case
        (tree / "prelude.g").write_bytes(Path("src/prelude.g").read_bytes())
        (tree / "probe.g").write_text(f"""const N0 int = 1
{chain}type Job = rec data arr N63 byte
type Queue = wchan Job
fn child x Queue = {{ let _ = N0 }}
fn main = {{ let _ = prog child }}
""")
        yield "deferred_queue", "probe.main", freeze(tree, "probe.main")
        record = "Long" + "x" * 29
        param = "x" * 33
        (tree / "probe.g").write_text(f"""type {record} = rec n int
fn take {param} = {{ }}
fn main x {record} = take x
""")
        yield "display_names", "probe.main", freeze(tree, "probe.main")
        word = "w" * 590
        (tree / "probe.g").write_text(f"fn helper {word} int = arr 1 {word}\nfn main = {{ let _ = sourceof helper }}\n")
        yield "long_local", "probe.main", freeze(tree, "probe.main")
        (tree / "probe.g").write_text("""fn helper = arr 1 print
fn shadow print int = arr 1 print
fn main = { let _ = sourceof helper; let _ = sourceof shadow }
""")
        yield "printer_word", "probe.main", freeze(tree, "probe.main")
        (tree / "probe.g").write_text("""type Box T = rec val T
type Count = u32
fn choose ignored, x T, convert (fn T -> U) -> U = { let _ = ignored; convert x }
fn value x Box (arr 3 Count) -> Count = x.val[0]
fn main = {
  let _ = choose true 3 { it + 1 }
  let _ = value (Box { arr 3 Count })
}
""")
        yield "generic_signatures", "probe.main", freeze(tree, "probe.main")
        # At offset 249 the complete "arr " prefix no longer fits.
        for pos in (-1, 20):
            params = ", ".join(f"x{i} int" if i == pos else f"x{i} arr 3 byte" for i in range(32))
            args = " ".join("0" if i == pos else "(arr 3 byte)" for i in range(32))
            (tree / "probe.g").write_text(f"fn many {params} = {{ }}\nfn main = many {args}\n")
            yield "long_signature" if pos < 0 else "long_prefix", "probe.main", freeze(tree, "probe.main")
        (tree / "probe.g").write_text("""const pair int = 2
const N int = 3pair
fn take x arr N byte -> byte = x[0]
fn main = { let _ = take (arr 6 byte) }
""")
        yield "scaled_helper", "probe.main", freeze(tree, "probe.main")
        (tree / "probe.g").write_bytes(Path("tests/compiler/generic.g").read_bytes())
        yield "generic", "probe.main", freeze(tree, "probe.main")
    for name in ("tests.hello.main", "tests.compiler.rebuild.main", "sys.home.main"):
        yield name, name, freeze("src", name)


def records(data):
    pos = 0
    while pos < len(data):
        size, = struct.unpack_from("<I", data, pos)
        pos += 4
        yield pos, data[pos:pos + size]
        pos += size
    assert pos == len(data)


def compare(peer, root, data, name, expected_refs=None, manifest=None):
    limit = 12 + 65535 * (100 + 16) + 4 * (1 << 19) + 44 * (2304 << 10)
    op = 0xffffffff if manifest is None else 0xfffffffd
    result = test.exchange(peer, struct.pack("<I", op) + root + data, limit + 48 + 65535 * (69 + 258) + 60 * 32)
    entry, tokens, total = struct.unpack_from("<III", result)
    nroots, nassets, npins, boot = struct.unpack_from("<III32s", result, len(result) - 44)
    length, = struct.unpack_from("<I", result, len(result) - 48)
    start = len(result) - 48 - length
    end = start - 36 * nroots
    roots = struct.iter_unpack("<I32s", result[end:start])
    declared = result[start:-48]
    base = end - 32 * (nassets + npins) - total
    flags = result[base:base + total]
    assets = result[base + total:base + total + 32 * nassets]
    pins = iter(struct.iter_unpack("32s", result[base + total + 32 * nassets:end]))
    result = result[:base]
    links = 12 + total * 100
    rows = list(struct.iter_unpack("<9I32s32s", result[12:links]))
    if manifest is not None:
        roles, binary = {}, {}
        for row, role in zip(rows, flags):
            member = data[row[2]:row[3]]
            if role:
                roles[member] = role
            if role & 4:
                binary[member], = next(pins)
        assert next(pins, None) is None
        schemas = {data[rows[i][2]:rows[i][3]]: value for i, value in roots}
        expected_boot, expected_assets, expected_roles, expected_binary, expected_schemas, signatures = manifest
        pos = 0
        signatures = signatures.copy()
        while pos < len(declared):
            i, length = struct.unpack_from("<HB", declared, pos)
            member = data[rows[i][2]:rows[i][3]]
            pos += 3
            expected = signatures.pop(member)
            actual = declared[pos:pos + length]
            assert actual == expected, (name, member, expected, actual)
            pos += length
        assert pos == len(declared) and not signatures, (name, list(signatures)[:10])
        assert len(schemas) == nroots and schemas == expected_schemas, (name, schemas, expected_schemas)
        assert boot == expected_boot, (name, expected_boot.hex(), boot.hex())
        assert assets == expected_assets, (name, expected_assets.hex(), assets.hex())
        assert roles == expected_roles, (name, sorted(roles.items() ^ expected_roles.items())[:10])
        assert binary == expected_binary, (name, binary, expected_binary)
    base = links + 4 * sum(row[7] for row in rows)
    targets = struct.iter_unpack("<I", result[links:base])
    spans = list(struct.iter_unpack("<4I", result[base:base + 16 * tokens]))
    nodes = list(struct.iter_unpack("<7I", result[base + 16 * tokens:]))
    objects = dict(records(data))
    texts = []
    # Derive spans from the records independently of the reader's offsets.
    expected = {}
    positions = {digest(obj): pos for pos, obj in objects.items()}
    for group, obj in objects.items():
        if obj[0] != 4:
            continue
        members, = struct.unpack_from("<I", obj, 1)
        pos = group + 5
        for index in range(members):
            end = data.index(0, pos)
            text = positions[data[end + 1:end + 33]]
            count, = struct.unpack_from("<I", data, end + 33)
            edges = end + 37
            expected[group, index] = (pos, end, text, text + len(objects[text]), edges, count)
            pos = edges
            for _ in range(count):
                pos = data.index(0, pos) + 33
        assert pos == group + len(obj)
    for j, row in enumerate(rows):
        group, index, start, end, text, stop, edges, count, node, thash, source = row
        assert expected.pop((group, index)) == (start, end, text, stop, edges, count)
        assert thash == digest(objects[text])
        identity = digest(objects[group])
        if struct.unpack_from("<I", objects[group], 1)[0] > 1:
            identity = digest(b"\x05" + identity + struct.pack("<I", index))
        assert source == identity
        if j == entry:
            assert data[start:end].decode() == name and source == root
        for _ in range(count):
            target = rows[next(targets)[0]]
            stop_name = data.index(0, edges)
            assert data[edges:stop_name] == data[target[2]:target[3]]
            assert data[stop_name+1:stop_name+33] == (bytes(32) if group == target[0] else target[10])
            edges = stop_name + 33
        assert data[text] == 1
        texts.append(data[text + 1:stop])
    assert not expected and entry < len(rows)
    control = subprocess.check_output([test.BUILD / "syntax", "--stored"], input=lex.unit(*texts))
    pos = tok = 0
    seen = set()
    declarations = {}
    references = {}
    for row in rows:
        member = data[row[2]:row[3]]
        declarations[nodes[row[8]][1] + 1] = member
        ntok, count = struct.unpack_from("<2I", control, pos)
        pos += 8
        for index in range(tok, tok + ntok):
            offset, length, kind = struct.unpack_from("<IIB", control, pos)
            assert spans[index][:3] == (row[4] + 1 + offset, length, kind)
            target = spans[index][3]
            if target:
                if target & (1 << 31):
                    if kind == 3:
                        references[member, offset] = f"#{target & 0x7fffffff}".encode()
                else:
                    references[member, offset] = target
            pos += 12
        root, tail = struct.unpack_from("<II", control, pos)
        pos += 8
        end = pos + 28 * count
        tree = list(struct.iter_unpack("<7I", control[pos:end]))
        assert root and not tail
        for n in tree:
            if n[0] & 255 == 10:  # Variant declaration
                off, length, _, _ = spans[tok + n[1]]
                declarations[tok + n[1] + 1] = member[:member.rfind(b".") + 1] + data[off:off+length]
        syntax.walk(tree, nodes, [(root, row[8])], seen, tok)
        pos = end
        tok += ntok
    assert pos == len(control) and tok == tokens
    if expected_refs is not None:
        for key, target in references.items():
            if isinstance(target, int):
                references[key] = declarations[target]
        if references != expected_refs:
            diff = [(key, expected_refs.get(key), references.get(key))
                    for key in sorted(expected_refs.keys() | references.keys())
                    if expected_refs.get(key) != references.get(key)]
            raise AssertionError((name, len(diff), diff[:10]))
    print(name, len(references), "bindings", len(objects), "objects", total, "definitions", tokens, "tokens", len(seen), "nodes")


def syntax_error(peer, root, data, namespace, source):
    control = subprocess.run([test.BUILD / "syntax", "--stored", namespace],
                             input=lex.unit(source), capture_output=True)
    assert control.returncode == 1 and not control.stdout
    first = control.stderr.partition(b"\n")[0]
    result = test.exchange(peer, b"\xff" * 4 + root + data, 0, first,
                           diagnostic_limit=len(source) + 1024)
    assert result == first, (result, first)


def namespace_limits(peer):
    for size in (4096, 4097, 4098, 1021, 1022):
        # The last case has one intermediate directory and 1022 leaves.
        names = [f"old.f{i:04}".encode() if size > 1022 else f"old.n{i:04}.f".encode()
                 for i in range(size)]
        group = bytearray(b"\x04" + struct.pack("<I", size))
        texts = []
        for i, name in enumerate(names):
            target = names[(i + 1) % size]
            text = b"\x01fn " + name.split(b".")[-1] + b" = @" + target + b" ()\n"
            texts.append(text)
            group += name + b"\0" + digest(text) + struct.pack("<I", 1) + target + bytes(33)
        selector = b"\x05" + digest(group) + bytes(4)
        data = lex.unit(selector, group, *texts)
        if size in (4096, 1021):
            compare(peer, digest(selector), data, names[0].decode())
        elif size > 4096:
            syntax_error(peer, digest(selector), data, "old", b"\n".join(t[1:] for t in texts))
        else:
            test.exchange(peer, b"\xff" * 4 + digest(selector) + data, 0, "more than 1024 namespaces")
    # The root is first on the wire. The other file is parsed first.
    a, z = b"\x01fn bad = {\n", b"\x01fn bad = 0x\n"
    child = b"\x04" + struct.pack("<I", 1) + b"a.bad\0" + digest(a) + bytes(4)
    root = (b"\x04" + struct.pack("<I", 1) + b"z.bad\0" + digest(z)
            + struct.pack("<I", 1) + b"a.bad\0" + digest(child))
    syntax_error(peer, digest(root), lex.unit(root, z, child, a), "a", a[1:])
    for namespace in ("old", "new"):
        for source in (b"fn bad = {\n", b"fn bad = \xff\n", b"fn bad = 0x" + b"g" * 5000 + b"\n"):
            text = b"\x01" + source
            group = b"\x04" + struct.pack("<I", 1) + namespace.encode() + b".bad\0" + digest(text) + bytes(4)
            syntax_error(peer, digest(group), lex.unit(group, text), namespace, source)


def bad_bindings(peer):
    def member(name, text, *edges):
        return (name + b"\0" + digest(text) + struct.pack("<I", len(edges))
                + b"".join(key + b"\0" + value for key, value in edges))

    def group(*members):
        return b"\x04" + struct.pack("<I", len(members)) + b"".join(members)

    def reject(reason, root, *objects):
        test.exchange(peer, b"\xff" * 4 + digest(root) + lex.unit(root, *objects), 0, reason)

    # G and C can use different wording. Compare the first diagnostic
    # code, definition and outer statement on identical source.
    def compare_site(source, helper=b"", reason=None, dependency=b""):
        name = helper.removeprefix(b"scrub ").split()[1] if helper else b""
        target = dependency.removeprefix(b"scrub ").split()[1] if dependency else b""
        # A variant names its owner in the edge, itself in the text.
        plain = (helper + source).replace(b"@", b"") if helper else source
        # lang reopens its input by path. A pipe at /dev/stdin can
        # already have lost its writer when the child opens it.
        with tempfile.NamedTemporaryFile(suffix=".g") as src:
            src.write(dependency + plain + b"\n")
            src.flush()
            control = subprocess.run(["_build/lang", "check", src.name, "main"], capture_output=True)
        assert control.returncode == 1 and control.stderr.startswith(b"E"), (source, control.stderr)
        site = b" ".join(control.stderr.split()[:2]) + b" "
        text = b"\x01" + source + b"\n"
        if helper:
            decl = b"\x01" + helper
            extra, edges = (), ()
            if dependency:
                body = b"\x01" + dependency
                leaf = group(member(target, body))
                extra, edges = (leaf, body), ((target, digest(leaf)),)
            callee = group(member(name, decl, *edges))
            root = group(member(b"main", text, (name, digest(callee))))
            data = lex.unit(root, text, callee, decl, *extra)
        else:
            root = group(member(b"main", text))
            data = lex.unit(root, text)
        packet = struct.pack("<I", 0xfffffffc) + digest(root) + data
        actual = test.exchange(peer, packet, 0, reason.encode() if reason else site)
        assert actual.startswith(site), (helper, source, actual, control.stderr)

    # A loan belongs to a send and stays outstanding on any path
    # that can skip the wait. Check loop exits as well as back edges.
    compare_site(b"""fn main = {
  let m = try memcreate 4096
  let _ = lend m
}""")
    compare_site(b"""fn main = {
  let m = try memcreate 4096
  await m
}""")
    compare_site(b"""fn main = {
  let tx, rx = channel cap Memory 1
  let m = try memcreate 4096
  try send tx (lend m)
  await m
  await m
  drop rx
}""")
    compare_site(b"""fn main = {
  let tx, rx = channel cap Memory 1
  let m = try memcreate 4096
  let p = try map u32 m
  try send tx (lend m)
  p[0] = 0
  drop rx
}""")
    compare_site(b"""fn main = {
  let tx, rx = channel cap Memory 1
  let m = try memcreate 4096
  try send tx (lend m)
  let _ = clone m
  drop rx
}""")
    compare_site(b"""fn main = {
  let tx, rx = channel cap Memory 1
  let m = try memcreate 4096
  try send tx (lend m)
  try send tx m
  drop rx
}""")
    compare_site(b"""fn main = {
  let tx, rx = channel cap Memory 1
  let m = try memcreate 4096
  try send tx (lend m)
  if true then await m
  let _ = map m
  drop rx
}""")
    compare_site(b"""fn main = {
  let tx, rx = channel cap Memory 1
  let m = try memcreate 4096
  try send tx (lend m)
  let _ = true && {
    await m
    true
  }
  let _ = map m
  drop rx
}""")
    compare_site(b"""fn main = {
  let tx, rx = channel cap Memory 1
  let m = try memcreate 4096
  for _ in 0..2 { try send tx (lend m) }
  drop rx
}""")
    compare_site(b"""fn main = {
  let tx, rx = channel cap Memory 1
  let m = try memcreate 4096
  loop {
    try send tx (lend m)
    break
    await m
  }
  drop rx
}""")
    compare_site(b"""fn main = {
  let tx, rx = channel cap Memory 1
  let m = try memcreate 4096
  select {
    send tx (lend m) _ => 1
    default => 0
  }
  drop rx
}""")

    # Destructuring leaves an owner in each individual binding.
    # A conditional move makes a later use invalid on the joined path.
    compare_site(b"""fn main tx wchan int = {
  let grant = Some @S { tx }
  let first = try grant
  let second = try grant
  try send first.tx 1
  try send second.tx 2
}""", b"type S = rec tx wchan int\n")
    compare_site(b"""fn main tx wchan int = {
  let n, grant = 42, Some @S { tx }
  if n == 42 then { let x = try grant; try send x.tx 1 }
  if let y = grant then try send y.tx 2
}""", b"type S = rec tx wchan int\n")
    compare_site(b"""fn main tx wchan int = {
  let x = @S { tx }
  let y = x
  try send x.tx 1
  try send y.tx 2
}""", b"type S = rec tx wchan int\n")

    # Moves join across alternatives. All select heads run before any
    # body, and the assignment value runs before the target index.
    compare_site(b"""fn main = {
  let tx, rx = channel int
  drop tx
  drop tx
  drop rx
}""")
    compare_site(b"""fn main = {
  let tx, rx = channel int
  let other = tx
  drop tx
  drop rx
  drop other
}""")
    compare_site(b"""fn main = {
  let tx, rx = channel int
  if true then drop tx
  drop tx
  drop rx
}""")
    compare_site(b"""fn main = {
  let tx, rx = channel int
  for _ in 0..2 { drop tx }
  drop rx
}""")
    compare_site(b"""fn main = {
  let tx, rx = channel int
  let out, input = channel wchan int
  select {
    default => drop tx
    send out tx _ => { }
  }
  drop input
  drop rx
}""")
    compare_site(b"""fn main = {
  let tx, rx = channel int
  let out, input = channel wchan int
  select {
    send out tx _ => { }
    default => drop tx
  }
  drop input
  drop rx
}""")
    compare_site(b"""fn main = {
  let tx, rx = channel int
  let out, input = channel wchan int
  select {
    send out tx _ => { }
    default => { }
  }
  drop tx
  drop input
  drop rx
}""")
    compare_site(b"""fn main = {
  let m = try memcreate 4096
  drop m
  assert memsize m == 4096
}""")
    compare_site(b"""fn main = {
  var m = try memcreate 4096
  var a = arr 1 opt cap Memory
  a[{
    assert memsize m == 4096
    0
  }] = {
    m
  }
}""")

    compare_site(b"fn main = { if let y = Some (@make ())[0..1] then { let _ = y.len } }",
                 b"fn make -> arr 2 int = arr 2 int\n")

    compare_site(b"""fn main = {
  match Some (@make ())[0..1] {
    Some y => {
      var z = y
      z = (@make ())[0..1]
      let _ = z.len
    }
    None => { }
  }
}""", b"fn make -> arr 2 int = arr 2 int\n")

    # Dependencies precede users. Check that neither a child program
    # nor the hash walk changes which initializer fails first.
    def compare_order(*decls):
        groups, objects = {}, []
        for line in decls:
            name = line.removeprefix(b"scrub ").split()[1]
            keys = set(re.findall(rb"@(\w+)", line))
            if b"print " in line and b"printflush" in groups:
                keys.update((b"printint", b"printflush"))
            edges = [(key, bytes(32) if key == name else digest(groups[key])) for key in sorted(keys)]
            text = b"\x01" + line + b"\n"
            groups[name] = group(member(name, text, *edges))
            objects.extend((groups[name], text))
        plain = b"\n".join(decls).replace(b"@", b"") + b"\n"
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / "prelude.g").write_bytes(plain)
            control = subprocess.run(["_build/lang", "check", tmp, "main"], capture_output=True)
        assert control.returncode == 1 and control.stderr.startswith(b"E"), control.stderr
        site = b" ".join(control.stderr.split()[:2]) + b" "
        data = digest(groups[b"main"]) + lex.unit(*objects[-2:], *objects[:-2])
        for op in (0xfffffffc, 0xfffffffb, 0xfffffffa):
            actual = test.exchange(peer, struct.pack("<I", op) + data, 0, site)
            assert actual.startswith(site), (decls, actual, control.stderr)

    for kind, initial in (("int", "1"), ("bool", "true")):
        chain = [f"const N0 {kind} = {initial}".encode()]
        chain.extend(f"const N{i} {kind} = @N{i-1}".encode() for i in range(1, 65))
        compare_order(*chain, b"fn main = { let _ = @N64 }")
        if kind == "int":
            compare_order(*chain, b"fn main = {\n  let _ = arr @N0 byte\n  let _ = @N64\n  let _ = !1\n}")
            compare_order(*chain, b"fn main x arr @N0 byte = {\n  let _ = @N64\n  let _ = !1\n}")
            compare_order(*chain, b"type One = rec field arr @N0 byte",
                          b"fn main x @One = {\n  let _ = @N64\n  let _ = !1\n}")
        for first, second in ((b"@BAD", b"@N64"), (b"@N64", b"@BAD")):
            compare_order(*chain, b"const BAD bool = !1",
                          b"fn main = {\n  let _ = " + first + b"\n  let _ = " + second + b"\n}")
    for use in (b"@Outer { }", b"arr 1 @Outer"):
        compare_order(b"const Q byte = 1", b"const BADARG int = @Q", b"const BADBOX int = @Q",
                      b"type Arg = rec xs arr @BADARG byte", b"type Box T = rec xs arr @BADBOX byte, val T",
                      b"type Outer = rec x @Box @Arg", b"fn main = { let _ = " + use + b" }")
    globals_ = [b"global g0 bool = true"]
    globals_.extend(f"global g{i} bool = @g{i-1}".encode() for i in range(1, 65))
    for first, second in ((b"@BAD", b"@g64"), (b"@g64", b"@BAD")):
        compare_order(*globals_, b"const BAD bool = !1",
                      b"fn main = {\n  let _ = " + first + b"\n  let _ = " + second + b"\n}")
    compare_order(b"global g0 bool", *globals_[1:], b"fn main = { let _ = @g64 }")
    compare_order(b'const S str = "x"', b"global g1 str = @S",
                  *(f"global g{i} str = @g{i-1}".encode() for i in range(2, 65)),
                  b"fn main = { let _ = @g64 }")
    compare_order(b"const Q byte = 1", b"const BAD int = @Q", b"type One = rec field arr @BAD byte",
                  b"fn main = {\n  let _ = @One { }\n  let _ = binary print\n}")
    compare_order(b"const LEN int = 4", b"type Row = arr @LEN byte", b"fn main = { let _ = arr @Row }")
    compare_order(b"const LEN int = 4", b"fn main = { let _ = arr 1 (arr @LEN byte) }")
    for body in (b"arr @LEN byte", b"rec data arr @LEN byte"):
        compare_order(b"const LEN int = 4", b"type Row = " + body,
                      b"fn sink x T = {\n  let _ = x\n  let _ = arr 1 @Row\n}",
                      b"fn later = { let _ = !1 }", b"fn main = {\n  @sink 1\n  @sink true\n  @later ()\n}")
    for bad in (b"1 / 0", b"true"):
        compare_order(b"const BAD int = " + bad, b"fn main x int = { let _ = arr @BAD byte }")
        compare_order(b"const BAD int = " + bad,
                      b"fn main x int = {\n  match x {\n    @BAD => { }\n    _ => { }\n  }\n}")
    compare_order(b"const BAD int = 1 / 0",
                  b"global key int = {\n  let _ = arr @BAD byte\n  1\n}",
                  b"fn main = { let _ = binary @key }")
    compare_order(b"const Q byte = 1", b"const BAD int = @Q",
                  b"fn main = {\n  let _ = arr @BAD byte\n  let _ = binary print\n}")
    compare_order(b"const N int = 2", b"const M int = 3", b"type One = rec field arr @N byte",
                  b"type Two = rec field arr @M byte", b"global a @One", b"global b @Two",
                  b"fn check x T = { let _ = x.field }", b"fn later = { let _ = !1 }",
                  b"fn main = {\n  @check @a\n  @check @b\n  @later ()\n}")
    for first, second in ((b"prog @child", b"@later ()"), (b"@later ()", b"prog @child")):
        compare_order(b"const BAD bool = !1", b"fn child = { let _ = @BAD }",
                      b"fn later -> bool = {\n  let _ = binary print\n  true\n}",
                      b"fn main = {\n  let _ = " + first + b"\n  let _ = " + second + b"\n}")
    for use in (b"@X", b"binary @X"):
        compare_order(b'const S str = "hi"', b"const X str = @S", b"fn main = { let _ = " + use + b" }")
    compare_site(b"fn main = { let _ = 1@pair }", b"const pair int = 1 / 0\n", "division by zero")
    compare_site(b"fn main = { let _ = 1@pair }", b"const pair int = @N\n", "division by zero",
                 dependency=b"const N int = 1 / 0\n")
    compare_site(b"fn main = { let _ = @X }", b"const X bool = 1@pair == 1\n", "division by zero",
                 dependency=b"const pair int = 1 / 0\n")
    for value in (b"opt int = None", b"arr 3 int = arr 3 int"):
        compare_order(b"const X " + value, b"fn main = { let _ = @X }")
    compare_order(b"const EARLY bool = !1", b"fn first -> bool = @EARLY", b"fn second -> bool = 1",
                  b"global key bool = @first ()", b"fn main = {\n  let _ = @key\n  let _ = @second ()\n}")
    for first, second in ((b"@BAD", b"@NUM"), (b"@NUM", b"@BAD")):
        compare_order(b"const BAD bool = !1", b"const NUM int = 1 / 0",
                      b"fn main = {\n  let _ = " + first + b"\n  let _ = " + second + b"\n}")
    for bad in (b"!1", b"1 / 0 == 0"):
        for first, second in ((b"@key", b"@second ()"), (b"@second ()", b"@key")):
            compare_order(b"const EARLY bool = " + bad, b"const LATE bool = 1 / 0 == 0",
                          b"fn first -> bool = @EARLY", b"fn second -> bool = @LATE",
                          b"global key bool = @first ()",
                          b"fn main = {\n  let _ = " + first + b"\n  let _ = " + second + b"\n}")

    compare_order(b"fn child = { true }", b"fn printflush = { }", b"fn printint x int = { true }",
                  b'fn main = {\n  let _ = prog @child\n  print "hi"\n}')
    compare_order(b"global a int = true", b"global b int = false", b"fn child = { let _ = @a }",
                  b"fn printflush = { }", b"fn printint x int = { let _ = @b }",
                  b'fn main = {\n  let _ = prog @child\n  print "hi"\n}')
    for first, second in ((b"prog @child", b"@other ()"), (b"@other ()", b"prog @child")):
        compare_order(b"global a int = true", b"global b int = false",
                      b"fn child = { let _ = @a }", b"fn other = { let _ = @b }",
                      b"fn main = {\n  let _ = " + first + b"\n  let _ = " + second + b"\n}")
    one = b"fn one -> int = {\n  yield ()\n  1\n}"
    two = b"fn two -> int = {\n  yield ()\n  2\n}"
    a = b"global a int = {\n  let _ = @b\n  @one ()\n}"
    main = b"fn main = { let _ = @a }"
    compare_order(one, two, b"global b int = @two ()", a, main)
    compare_order(one, b"global b int = @one ()", a, main)
    compare_order(b"global a int = {\n  yield ()\n  1\n}",
                  b"global b int = {\n  yield ()\n  2\n}",
                  b"fn child = { let _ = @a }",
                  b"fn other = {\n  let _ = @b\n  let _ = @a\n}",
                  b"fn main = {\n  let _ = prog @child\n  @other ()\n}")

    compare_order(b"global a int = {\n  yield ()\n  1\n}",
                  b"global b int = {\n  yield ()\n  2\n}",
                  b"fn child = { let _ = @a }", b"fn other = { let _ = @b }",
                  b"fn main = {\n  let _ = prog @child\n  @other ()\n  @child ()\n}")

    compare_order(one, two, b"global a int = @one ()", b"global b int = @two ()",
                  b"fn child = { let _ = @a }", b"fn printflush = { }",
                  b"fn printint x int = {\n  let _ = @b\n  let _ = @a\n}",
                  b'fn main = {\n  let _ = prog @child\n  print "hi"\n}')
    compare_order(one, two, b"global b int = @two ()", a, b"fn printflush = { }",
                  b"fn printint x T = { let _ = @a }",
                  b'fn main = {\n  print "hi"\n  let _ = sourceof @printint\n}')

    # Generic callers select the last equivalent target after type erasure.
    wipe = b"scrub fn wipe x T -> bool = true"
    compare_order(b"type Count = int", wipe,
                  b"fn launch x T = { let _ = spawn coro @wipe x }",
                  b"fn helper = { let _ = @wipe 1 }",
                  b"fn main x @Count = {\n  @launch x\n  @helper ()\n}")
    for launch, deep in ((b"spawn coro ", b""), (b"", b"spawn coro ")):
        compare_order(b"type Count = int", wipe,
                      b"fn launch x T = { let _ = " + launch + b"@wipe x }",
                      b"fn deep = { let _ = " + deep + b"@wipe 1 }", b"fn helper = @deep ()",
                      b"fn main x @Count = {\n  @helper ()\n  @launch x\n}")
    for param in (b"T", b"int"):
        compare_order(b"type Text = str", b'const TEXT @Text = "abc"', wipe,
                      b"scrub fn other x int -> bool = true",
                      b"fn launch x " + param + b" = { let _ = spawn coro @wipe @TEXT }",
                      b'fn helper = { let _ = @wipe "x" }',
                      b"fn main = {\n  @launch 1\n  let _ = @other 1\n  @helper ()\n}")

    nested = (b"scrub fn one x int -> bool = true", b"scrub fn two x int -> bool = true",
              b"global b bool = @two 1", b"global a bool = {\n  let _ = @b\n  @one 1\n}")
    compare_order(*nested[:2], b"fn ignore f (fn) = { }",
                  b"fn main = {\n  @ignore {\n    let _ = @one 1\n    let _ = @two 2\n  }\n}")
    compare_order(*nested, main)
    compare_order(*nested, b"fn printflush = { }", b"fn printint x T = { let _ = @a }",
                  b'fn main = {\n  print "hi"\n  let _ = sourceof @printint\n}')
    compare_site(b'fn main = { let _ = @outer "x" }', b'scrub fn outer x str -> bool = @inner x\n',
                 dependency=b'scrub fn inner x str -> bool = {\n  yield ()\n  true\n}\n')
    for call, callee, dependency in (
            (b'@wipe "x"', b'x str -> bool = @wait ()', b'fn wait -> bool = {\n  yield ()\n  true\n}\n'),
            (b'@wipe "x"', b'x str -> bool = {\n  let _ = spawn coro @idle\n  true\n}', b'fn idle = { }\n'),
            (b'spawn coro @wipe "x"', b'x str -> bool = true', b''),
            (b'@wipe { true }', b'f (fn -> bool) -> bool = f ()', b''),
            (b'@wipe ()', b'-> bool = true', b''),
            (b'@wipe "x"', b'x str -> int = 1', b''),
            (b'@wipe 1', b'x T -> bool = true', b'')):
        compare_site(b"fn main = { let _ = " + call + b" }", b"scrub fn wipe " + callee + b"\n",
                     dependency=dependency)

    for ty in (b"rec x arr arr byte, x int", b"rec x arr arr byte, y int in x",
               b"rec x arr arr byte, x int in x",
               b"enum#byte A#0 x arr arr byte | B#0"):
        compare_order(b"type Bad = " + ty, b"fn main a @Bad = { }")
    for ty in (b"ref str", b"slice ref int"):
        compare_order(b"persist bad " + ty, b"fn main = { let _ = @bad }")

    # A signature needs its fields before suspension is checked.
    for ty in (b"rec x int, x int", b"rec x str, y int in x", b"enum#byte A#0 | B#0"):
        bad = b"type Bad = " + ty
        compare_order(bad, one, b"global a int = @one ()", b"fn main x @Bad = { let _ = @a }")
        for fields in (b"a @Bad, b @Other", b"b @Other, a @Bad"):
            compare_order(bad, b"type Other = rec y int, y bool", b"type Pair = rec " + fields,
                          b"fn main x @Pair = { }")

    for parent in (b"rec y int in z, c @Late", b"rec y int, y int, c @Late", b"rec c @Late, y int in z",
                   b"enum#byte A#0 | B#0 c @Late", b"enum#byte A#0 c @Late | B#0"):
        compare_order(b"type Late = rec x int, x bool", b"type Outer = " + parent, b"fn main x @Outer = { }")

    for fields in (b"x int, x int, b @Other", b"b @Other, x int, x int"):
        compare_order(b"type Other = rec y int, y int", b"type Pair = rec " + fields,
                      b"fn main x @Pair = { let _ = !1 }")
    compare_order(b"type Pair = rec x int, x int", b"fn main x @Pair = { let _ = !1 }")

    compare_order(b"type Pair = rec x int, x int, later arr 0 byte", b"fn main x @Pair = { }")
    compare_order(b"const BAD int = 1 / 0", b"type Pair = rec x int, x int, later arr @BAD byte",
                  b"fn main x @Pair = { }")
    compare_order(b"type Pair = rec x int, earlier arr 0 byte, x int", b"fn main x @Pair = { }")
    compare_order(b"const BAD int = 1 / 0", b"type Pair = rec earlier arr @BAD byte, x int, x int",
                  b"fn main x @Pair = { }")

    compare_order(b"type Pair = rec x int, x int, n arr 0 byte",
                  b"fn main = {\n  let _ = !1\n  let _ = @Pair { }\n}")
    compare_order(b"const BAD int = 1 - 1", b"type Pair = rec n arr @BAD byte, x int, x int",
                  b"fn main x @Pair = { }")
    compare_order(b"const Q byte = 2", b"const BAD int = @Q / 0", b"type Pair = rec n arr @BAD byte",
                  b"fn main x @Pair = { }")

    for params in (b"x @Pair, y arr 0 byte", b"y arr 0 byte, x @Pair"):
        compare_order(b"type Pair = rec x int, x int", b"fn f " + params + b" = { }", b"fn main = @f 1 2")
    compare_order(b"type Span = int", b"fn helper x (fn packed @Span, arr 0 int) = { }", b"fn main = @helper { }")
    compare_order(b"type Span = int", b"fn helper x packed @Span, y arr 0 int = { }", b"fn main = @helper 1 2")
    compare_order(b"type Span = packed int", b"fn helper x @Span, y packed int = { }", b"fn main = @helper 1 2")
    compare_order(b"type Pair T = enum A x T | B", b"fn main x packed @Pair = { }")
    for field in (b"packed @Thing int", b"(fn packed int, @Thing)", b"(fn @Thing, packed int)"):
        compare_order(b"type Thing = rec x arr 0 int", b"type Doc = rec x " + field, b"fn main x @Doc = { }")
    compare_order(b"type Doc = (fn packed int, arr 0 int)", b"fn main x @Doc = { }")
    compare_order(b"const BAD int = 1 / 0", b"type Doc = (fn packed int, arr @BAD int)", b"fn main x @Doc = { }")
    compare_order(b"type Thing = arr 0 int", b"type Doc = packed @Thing int", b"fn main x @Doc = { }")
    compare_order(b"type Loop = packed @Loop", b"fn main x @Loop = { }")
    compare_order(b"type Pair T = rec x arr 0 byte", b"fn main x packed @Pair = { }")
    compare_order(b"type Pair T = rec x packed int", b"fn main x packed @Pair = { }")
    compare_order(b"fn main x packed cap Unknown = { }")
    compare_order(b"type Flag = enum#byte Off#0 | On#1", b"type Bit = packed @Flag",
                  b"fn helper x arr 1 packed @Bit = { }", b"fn main y arr 1 @Flag = @helper y")
    compare_order(b"type Px = int", b"type Flag T = enum#byte Off#0 | On#1",
                  b"type Bit = packed @Flag @Px", b"type Bits = packed @Bit",
                  b"fn take a @Flag T, b T = { }", b'fn main x @Bits = {\n  let n = 1\n  @take x n\n}')
    generic = (b"type Flag T = enum#byte Off#0 | On#1", b"type Bit = packed @Flag int")
    for tag in (b"opt ", b"opt opt "):
        compare_order(*generic, b"type Bits = packed @Bit", b"type Pair = rec x opt @Bits, y bool",
                      b"fn take y T, x " + tag + b"@Flag T = { }", b"fn main p @Pair = @take p.y p.x")
    for first in (b"true", b"1"):
        compare_order(b"type Flag T = enum Off | On n T", b"fn take y T, x opt packed @Flag T = { }",
                      b"fn main p opt @Flag int = @take " + first + b" p")
    for target, source in ((b"opt opt T", b"opt int"), (b"opt view T", b"opt arr int"),
                           (b"opt slice T", b"opt arr int"), (b"opt opt link T", b"opt opt ref int")):
        compare_order(b"fn take y T, x " + target + b" = { }", b"fn main x " + source + b" = @take true x")
    for tag in (b"opt ", b"opt opt "):
        compare_order(*generic, b"type Bits = packed @Bit",
                      b"fn take x " + tag + b"@Flag T = { }", b"fn main x " + tag + b"@Bits = @take x")
    tags = (b"type Flag = enum#byte Off#0 | On#1", b"type Bit = packed @Flag", b"type Bits = packed @Bit")
    for op in (b"<", b"<=", b"-"):
        compare_order(*tags, b"fn main x @Bits = { let _ = x " + op + b" x }")
    for target, source in ((b"Flag", b"Bits"), (b"Bits", b"Flag")):
        compare_order(*tags, b"fn helper y @" + target + b" = { }", b"fn main x @" + source + b" = @helper x")
    compare_order(b"type Span = int", b"type Doc = packed @Span", b"fn main x @Doc = { }")
    compare_order(b"type Doc = packed int", b"fn main x @Doc = { }")
    compare_order(b"type Doc = rec x packed int", b"fn main x @Doc = { }")
    compare_order(b"fn helper x packed int = { }", b"fn main = @helper (loop { })")
    compare_order(b"const ZERO int = 0", b"fn main = {\n  let _ = 1\n  let _ = arr @ZERO byte\n}")
    compare_order(b"fn main = { let _, _ = channel arr 0 int 1 }")
    compare_order(b'fn main = {\n  let _ = 1\n  let _ = decode buffer 0 int "x"\n}')
    compare_order(b"type Row = arr 0 int", b"fn main a @Row = { }")
    compare_order(b"const BAD int = 1 / 0", b"type Row = arr @BAD int", b"fn main a @Row = { }")

    compare_order(b"type Row = arr 0 int", b"type Pair = rec x int, x int",
                  b"fn f x @Pair, y @Row = { }", b"fn main = @f 1 2")
    compare_order(b"const Q byte = 2", b"const BAD int = @Q / 0", b"fn f x arr @BAD int = { }",
                  b"global g bool = {\n  let _ = prog @f\n  true\n}", b"fn main = { let _ = @g }")
    compare_order(b"const BAD int = 1 / 0", b"fn f x arr @BAD int = { }", b"fn main = { let _ = prog @f }")
    compare_order(b"const BAD int = 1 / 0", b"type Row = arr @BAD int", b"fn f x @Row = { }",
                  b"fn main = { let _ = prog @f }")

    for payload in (b"arr arr byte", b"obj str", b"arr 4294967295 int"):
        root = b"persist doc opt link " + payload
        compare_order(root, b"fn main = { commit @doc }")
        compare_order(root, b"fn main = {\n  let _ = 1\n  let _ = @doc\n}")
        compare_order(root, b"fn read = { let _ = @doc }", b"fn main = {\n  commit @doc\n  @read ()\n}")
        compare_order(root, b"global init int = {\n  let _ = @doc\n  1\n}", b"fn main = { let _ = @init }")

    # The generic printer is reachable but never instantiated.
    # The join belongs to the initializer before its first statement.
    compare_order(b"global doc opt link arr arr int = None", b"fn printflush = { }",
                  b"fn printint x T = { let _ = @doc }", b'fn main = print "hello"')
    linked = b"persist doc opt link arr arr int"
    compare_order(linked, b"fn take x T = { let _ = x }", b"fn main = @take @doc")
    compare_order(linked, b"persist bad opt link obj str", b"fn take a int, b opt link obj str = { }",
                  b"fn main = @take (if @doc then 1 else 0) @bad")
    for kind in (b"persist ", b"global "):
        for payload in (b"arr arr int", b"obj str", b"slice link int"):
            compare_order(b"type Doc = rec bad opt link " + payload, kind + b"doc @Doc",
                          b"fn main = { let _ = @doc.bad }")
        compare_order(kind + b"doc arr 2 opt link arr arr int", b"fn main = { let _ = @doc[0] }")

    compare_order(b"fn give -> opt link arr arr int = None", b"fn main = { let _ = @give () }")
    bad = b"persist bad opt link obj str"
    compare_order(linked, bad, b"fn main = { @doc = if @bad then None else None }")
    compare_order(linked, bad, b"global xs arr 2 int",
                  b"fn main = { let _ = (if @doc then @xs else @xs)[if @bad then 0 else 1] }")

    compare_order(linked, bad, b"type Holder = rec s str", b"persist xs arr 2 @Holder", b"persist v @Holder",
                  b"fn main = { @xs[if @doc then 0 else 1] = if @bad then @v else @v }")
    for kind in (b"persist ", b"global "):
        compare_order(kind + b"xs buffer opt link arr arr int", b"fn main = { let _ = push @xs None }")
    compare_order(linked, bad, b"global xs arr 2 buffer 2 int",
                  b"fn main = { let _ = push @xs[if @doc then 0 else 1] (if @bad then 0 else 1) }")
    compare_order(b"fn give -> opt link arr arr int, int = None, 0", b"fn main = { let _, _ = @give () }")
    compare_order(b"fn take cb (fn opt link arr arr int) = cb None", b"fn main = @take { }")
    compare_order(b"fn take cb (fn int -> opt link arr arr int) = { let _ = cb 0 }",
                  b"fn main = @take { None }")
    compare_order(b'fn give x bool -> opt link arr arr int = {\n  if x then return None\n  None\n}',
                  b"fn main = { let _ = @give true }")
    compare_order(bad, b"persist xs arr 2 buffer 2 opt link arr arr int",
                  b"fn main = { let _ = push @xs[if @bad then 0 else 1] (if true then None else None) }")
    compare_order(bad, b"persist xs arr 2 opt link arr arr int",
                  b"fn main = { @xs[if @bad then 0 else 1] = { None } }")
    compare_order(b"fn take cb (fn opt link arr arr int) = cb (loop { })", b"fn main = @take { let _ = it }")
    compare_order(b'fn main = {\n  let tx, _ = channel opt link arr arr int\n  try send tx None\n}')
    compare_order(b'fn main = {\n  let _, rx = channel opt link arr arr int\n  select { recv rx _ => { } }\n}')
    compare_order(b'fn main = {\n  let _, rx = channel opt link arr arr int\n  for _ in rx { }\n}')
    owned = b"type Doc = rec field obj opt link arr arr int"
    compare_order(owned, b"persist doc @Doc", b"fn main = { newobj @doc.field None }")
    compare_order(owned, b"persist doc @Doc",
                  b'fn main = {\n  if let h = openobj @doc.field then {\n    objref h\n    drop h\n  }\n}')
    compare_order(b'fn main = { if decode opt link arr arr int "" then { } }')
    compare_order(linked, bad,
                  b'fn main = {\n  let tx, _ = channel int\n  select {\n    default => { let _ = @doc }\n    send tx (if @bad then 0 else 1) _ => { }\n  }\n}')
    compare_order(b'fn give -> opt link arr arr int = {\n  let _, rx = channel opt link obj str\n  select {\n    default => None\n    recv rx _ => None\n  }\n}',
                  b"fn main = { let _ = @give () }")
    record = b"type Doc = rec bad opt link arr arr int"
    compare_order(record, b"persist doc @Doc", b"fn main = { @doc = @Doc { bad = None } }")
    compare_order(record, b"global doc @Doc = @Doc { bad = None }", b"fn main = { let _ = @doc }")

    # Suspension precedes layout. Scrub signatures follow layout.
    wipe = b"scrub fn wipe x int -> bool = true"
    for ty in (b"opt cap Memory", b"int"):
        root = b"persist bad " + ty
        compare_order(root, b"global later arr arr byte", b"fn main = {\n  commit @bad\n  let _ = @later\n}")
        compare_order(root, wipe, b"fn main = {\n  let _ = @bad\n  let _ = @wipe 1\n}")
    uses = b"fn main = {\n  let _ = @bad\n  let _ = @wipe 1\n}"
    for ty in (b"int", b"arr arr byte"):
        compare_order(b"global bad " + ty, wipe, uses)
    compare_order(b"global bad arr arr byte", one, b"global a int = @one ()",
                  b"fn main = {\n  let _ = @bad\n  let _ = @a\n}")

    compare_order(b"global a arr arr byte", b"global b buffer 4 arr int",
                  b"fn child = { let _ = @a }",
                  b"fn other = {\n  let _ = @b\n  let _ = @a\n}",
                  b"fn main = {\n  let _ = prog @child\n  @other ()\n}")

    for body in (
            b"rec xs arr byte, ys arr arr byte",
            b"enum One xs arr 4294967295 byte, z byte | Two ys arr arr byte",
            b"rec xs buffer 4 arr byte", b"rec xs arr byte, b int",
            b"rec xs buffer buffer int", b"rec xs arr 2 arr byte",
            b"rec xs slice str", b"rec xs slice ref int", b"rec xs slice cap Memory",
            b"rec xs slice obj int", b"rec xs ref str", b"rec xs obj cap Memory",
            b"rec xs arr str", b"rec xs str, ys arr byte",
            b"rec xs arr 536870912 int", b"rec xs arr 4294967295 byte, z byte",
            b"rec xs buffer 4294967295 byte", b"enum One xs arr 4294967295 byte | Two",
            b"rec xs opt arr 4294967295 byte", b"rec xs arr 4294967287 byte, z int",
            b"enum#u32 One#1 xs arr 4294967292 byte | Two#2"):
        compare_site(b"fn main x @Bad = { }", b"type Bad = " + body + b"\n")

    for message in (b"ref int", b"view int", b"str", b"arr 2 str", b"obj int", b"arr ref int",
                    b"arr 17 cap Memory", b"arr cap Memory", b"buffer 1 cap Memory",
                    b"opt arr 1 cap Memory"):
        compare_site(b"fn main x @Bad = { }", b"type Bad = rec tx wchan " + message + b"\n")
    compare_site(b"fn main = { let _ = @tx }", b"global tx wchan str\n")
    for arg in (b"wchan str", b"rchan ref int", b"wchan arr 17 cap Memory", b"rchan arr cap Memory", b"arr arr int"):
        compare_order(b"fn main x " + arg + b" = { }")
    compare_order(b"fn helper x wchan str = { }", b"fn main x wchan str = @helper x")
    compare_order(b"fn helper x wchan T = { }", b"fn main x wchan str = @helper x")
    compare_order(b"type Text = str", b"fn helper x rchan @Text = { }", b"fn main x rchan @Text = @helper x")
    compare_site(b"fn main x @Bad = { }", b"type Bad = enum Left rx rchan str | Right\n")

    for payload in (b"str", b"arr 17 cap Memory", b"arr cap Memory", b"opt arr 2 cap Memory"):
        compare_order(b"fn main = { let _, _ = channel " + payload + b" 1 }")
        compare_order(b'fn main = {\n  let _ = 1\n  let _ = decode ' + payload + b' "x"\n}')
    compare_order(b'fn main = {\n  var xs = buffer str\n  push xs (try decode str "x")\n}')
    compare_order(b'fn main = { let _ = try decode arr 4294967295 byte "x" }')
    compare_order(b"fn take -> opt str = loop { }", b"fn main = { let _ = try @take () }")
    compare_order(b"fn take x int -> opt str = loop { }", b'fn main = {\n  let _ = try @take (if true then {\n    let _, _ = channel str 1\n    0\n  } else 0)\n}')
    compare_order(b"type Box T = rec x T", b'fn main = { let _ = @Box { x = try decode str "x" } }')
    compare_order(b"type Box T = rec x T", b'fn main = { let _ = @Box { x = try (if true then decode str "x" else None) } }')
    compare_order(b"type Box T = rec x T", b"type Item = rec y int", b"fn make -> @Item = @Item { 0 }",
                  b"fn main = { let _ = @Box { x = try @make () } }")
    compare_order(b"type Row T = rec y T, z int, xs T", b"fn pair -> arr int, int = loop { }",
                  b'fn main = {\n  let _ = @Row { xs = {\n    let _, _ = channel str 1\n    loop { }\n  }, z = {\n    let _ = decode str "x"\n    0\n  }, y = @pair () }\n}')
    for element in (b"arr int", b"int"):
        compare_order(b"type Row T = rec y wchan T, xs T",
                      b'fn main y wchan ' + element + b' = {\n  let _ = @Row { xs = {\n    let _, _ = channel str 1\n    loop { }\n  }, y = {\n    let _ = decode str "x"\n    y\n  } }\n}')
    compare_order(b'fn main = { let _ = try decode str "x" }')
    compare_order(b'fn main = { let _ = try { decode str "x" } }')
    compare_order(b"fn take x int -> opt str = loop { }", b"fn main = { if @take 0 then { } }")
    compare_order(b"fn take x int -> opt str = loop { }", b'fn main = {\n  if @take (if true then {\n    let _, _ = channel str 1\n    0\n  } else 0) then { }\n}')
    compare_order(b"fn take -> opt str = loop { }", b'fn main = {\n  let _ = (try @take ()).len\n  let _, _ = channel str 1\n}')
    compare_order(b"fn take -> opt arr arr int = loop { }", b'fn main = {\n  let _, _ = channel str 1\n  let _ = @take ()\n}')
    for ty in (b"str", b"arr 2 str", b"arr 17 cap Memory", b"arr cap Memory"):
        work = b"fn work x " + ty + b" = { }"
        compare_order(work, b"fn main x " + ty + b" = { let _ = spawn prog @work x }")
        compare_order(work, b"fn main x " + ty + b" = { let _ = spawn cell @work x }")
    for sig in (b"x int, cb (fn int) = cb x", b"cb (fn int), x int = cb x", b"cb (fn int) -> int = 1",
                b"x int, y int = { }", b"x int -> int = x", b"x T = { }"):
        for expr in (b"prog @work", b"spawn prog @work 0"):
            compare_order(b"fn work " + sig, b"fn main = { let _ = " + expr + b" }")
    compare_order(b"fn work cb (fn int) = cb 1",
                  b"fn main = {\n  let _ = 1\n  let _ = spawn prog @work (loop { })\n}")
    compare_order(b"fn work x view int = { }", b"fn main x view int = { let _ = spawn prog @work x }")
    compare_order(b"fn main p cap prog str = { let _ = spawn prog p (loop { }) }")
    compare_order(b"fn work x T = { }", b"fn main x arr byte = { let _ = spawn cell @work x }")
    compare_order(b"fn work a int, x arr byte = { }",
                  b"fn main x arr byte = { let _ = spawn cell @work 0 x }")
    for ty in (b"bool", b"slice bool", b"arr 2 bool", b"buffer 2 int", b"opt link int", b"cap Memory",
               b"slice arr int", b"slice buffer int"):
        compare_order(b"fn main m cap Memory = {\n  let _ = 1\n  let _ = map " + ty + b" m\n}")
    nested = b"arr 1 " * 32
    compare_order(b"type Leaf = rec a " + nested + b"int",
                  b"fn main m cap Memory = {\n  let _ = map " + nested + b"@Leaf m\n}")
    compare_order(b"type Data = rec x int, y bool", b"fn main m cap Memory = { let _ = map @Data m }")
    compare_order(b"type Mode = enum#byte A#0 | B#1", b"fn main m cap Memory = { let _ = map @Mode m }")
    for ty in (b"opt link int", b"arr 2 opt link int", b"buffer 2 opt link int"):
        compare_order(b"fn main x " + ty + b" = { let _ = encode x }")
        compare_order(b"fn main x " + ty + b" = {\n  var b = arr 64 byte\n  store b 0 x\n}")
    compare_order(b"type Node = rec next opt link int", b"fn main x @Node = {\n  let y = x\n  let _ = encode y\n}")
    compare_order(b'fn main x cap Memory = {\n  var y = x\n  let _ = copy ref y\n}')
    compare_order(b'fn main x arr cap Memory = {\n  var y = x\n  let _ = encode (copy ref y)\n}')
    compare_order(b'fn main x opt link int = {\n  var y = x\n  let _ = encode (copy ref y)\n}')
    compare_order(b"fn take x ref arr opt link int = { let _ = encode (copy x) }",
                  b'fn main z arr opt link int = {\n  var y = z\n  @take y\n}')
    compare_order(b'fn main x arr opt link int = {\n  var y = x\n  var r = ref y\n  let _ = encode (copy r)\n}')
    compare_order(b'fn main x arr opt link int = {\n  var y = x\n  var z = x\n  let _ = encode (copy (if true then ref y else ref z))\n}')
    compare_order(b"fn invoke r ref arr opt link int, cb (fn ref arr opt link int) = cb r",
                  b'fn main x arr opt link int = {\n  var y = x\n  @invoke y { let _ = encode (copy it) }\n}')
    compare_order(b'fn main x arr opt link int = {\n  var y = x\n  var r = Some (Some (ref y))\n  let _ = encode (copy try try r)\n}')
    layers = b"arr 1 " * 32
    compare_order(b"type Inner = rec y " + layers + b"opt link int",
                  b"type Box = rec mid @Inner, x " + layers + b"@Inner",
                  b'fn main b @Box = {\n  let x, _ = { b.x, 0 }\n  let _ = encode x\n}')
    compare_order(b"fn pick -> ref int = {\n  var n = 1\n  let p = ref n\n  return p\n}",
                  b"fn main = { let _ = @pick () }")
    for body in (b"var b = buffer 3 int\n  push b 1",
                 b"var n = 1\n  let o = Some (ref n)\n  match o {\n    Some y => y\n    None => panic \"a\"\n  }",
                 b"let y = {\n    var a = 1\n    ref a\n  }\n  y"):
        compare_order(b"fn pick -> ref int = {\n  " + body + b"\n}",
                      b"fn main = { let _ = @pick () }")
    for body in (b"let _, r = { 0, ref n }\n  r", b"let r, _ = { Some (ref n), 0 }\n  try r"):
        compare_order(b"fn pick -> ref int = {\n  var n = 1\n  " + body + b"\n}",
                      b"fn main = { let _ = @pick () }")
    compare_order(b"fn pick x ref int -> ref int = {\n  var n = 1\n  let r, _ = { x, ref n }\n  r\n}",
                  b"fn main = {\n  var n = 1\n  let _ = @pick n\n}")
    compare_order(b"fn pick -> ref int = {\n  let r, _ = {\n    var n = 1\n    ref n, 0\n  }\n  r\n}",
                  b"fn main = { let _ = @pick () }")
    compare_order(b"fn main = { let _, _ = { (arr 3 int)[0..1], 0 } }")
    compare_order(b"type Box = rec p ref int",
                  b"fn pick x ref int -> ref int = {\n  var n = 1\n  let r, _ = { x, @Box { p = ref n } }\n  r\n}",
                  b"fn main = {\n  var n = 1\n  let _ = @pick n\n}")
    compare_order(b"fn pick x ref int -> ref int = {\n  let y = Some (Some x)\n  try try y\n}",
                  b"fn main = {\n  var n = 1\n  let _ = @pick n\n}")
    compare_order(b"fn pick -> opt opt ref int = {\n  var n = 1\n  Some (Some (ref n))\n}",
                  b"fn main = { let _ = @pick () }")
    compare_order(b"type Box = rec p opt slice int",
                  b"fn pick -> slice int = {\n  var n = arr 2 int\n  try @Box { p = Some n[0..1] }.p\n}",
                  b"fn main = { let _ = @pick () }")
    compare_order(b"type Box = rec p opt opt ref int",
                  b"fn pick -> ref int = {\n  var n = 1\n  try try @Box { p = Some (Some (ref n)) }.p\n}",
                  b"fn main = { let _ = @pick () }")
    compare_order(b"fn pick x ref int -> ref int = {\n  var y = x\n  var a = 1\n  y = ref a\n  y\n}",
                  b"fn main = {\n  var n = 2\n  let _ = @pick n\n}")
    compare_order(b"fn make -> arr 2 int = arr 2 int", b"fn pick -> view int = (@make ())[0..1]",
                  b"fn main = { let _ = @pick () }")
    compare_order(b"fn pick -> view int = {\n  var a = arr 3 int\n  let r = ref a\n  copy r\n}",
                  b"fn main = { let _ = @pick () }")
    compare_order(b"type Wrap = rec xs arr 2 int", b"fn pick x ref @Wrap -> view int = if true then x.xs else x.xs",
                  b"fn main = {\n  var x = @Wrap { xs = arr 2 int }\n  let _ = @pick x\n}")
    compare_order(b"type Inner = rec value ref int", b"type Outer = rec inner @Inner",
                  b"fn pick -> ref int = {\n  var n = 1\n  @Outer { inner = @Inner { value = ref n } }.inner.value\n}",
                  b"fn main = { let _ = @pick () }")
    compare_order(b"fn pick x ref buffer int -> view int = copy x",
                  b"fn main = {\n  var z = buffer int\n  let _ = @pick z\n}")
    compare_order(b"type Wrap = rec xs arr 2 int", b"fn pick x ref @Wrap -> view int = (if true then copy x else copy x).xs",
                  b"fn main = {\n  var x = @Wrap { xs = arr 2 int }\n  let _ = @pick x\n}")
    compare_order(b"fn pick x ref int, z ref int -> ref int = {\n  var y = x\n  y = z\n  y\n}",
                  b"fn main = {\n  var a = 1\n  var b = 2\n  let _ = @pick a b\n}")
    compare_order(b"fn pick -> ref int = {\n  let y = {\n    var b = buffer 3 int\n    push b 1\n  }\n  y\n}",
                  b"fn main = { let _ = @pick () }")
    compare_order(b"type Wrap = rec xs arr 2 int", b"fn pick x ref @Wrap -> view int = (try { Some (copy x) }).xs",
                  b"fn main = {\n  var x = @Wrap { xs = arr 2 int }\n  let _ = @pick x\n}")
    compare_order(b"fn pick -> slice int = arr 2 int", b"fn main = { let _ = @pick () }")
    compare_order(b"type Wrap = rec xs arr 3 int", b"fn pick w @Wrap -> view int = w.xs",
                  b"fn main w @Wrap = { let _ = @pick w }")
    compare_order(b"fn pick x view int -> view int = {\n  var a = arr 2 int\n  if true then x else a[0..1]\n}",
                  b"fn main = {\n  var a = arr 3 int\n  let _ = @pick a\n}")
    node = b"type Node = rec next opt link int"
    compare_order(node, b"type Doc = rec child obj @Node", b"persist doc @Doc",
                  b"fn main xs arr 3 @Node = { newobj @doc.child xs[0] }")
    compare_order(node, b"global xs arr 3 @Node", b"global item @Node = @xs[0]",
                  b"fn main = { let _ = @item }")
    compare_order(node, b"global item @Node = {\n  let xs = arr 3 @Node\n  xs[0]\n}",
                  b"fn main = { let _ = @item }")
    for prefix in (b"", b"return "):
        compare_order(node, b"type Wrap = rec xs arr 3 @Node", b"fn run a T, cb (fn -> T, int) = { }",
                      b"fn main = {\n  var w = @Wrap { xs = arr 3 @Node }\n  @run w.xs[0..1] { " +
                      prefix + b"if true then { w.xs, 1 } else { w.xs[0..1], 1 } }\n}")
    compare_order(node, b"type Wrap = rec xs arr 3 @Node", b"fn run cb (fn -> T) = { }",
                  b"fn main = {\n  var w = @Wrap { xs = arr 3 @Node }\n  @run { if true then { w.xs[0..1], 1 } else { w.xs, 1 } }\n}")
    compare_order(b"fn run cb (fn -> opt int, T) = { let _, _ = cb () }",
                  b"fn main = @run { None, 1 }")
    compare_order(b"fn run cb (fn -> byte, T) = { let _, _ = cb () }",
                  b"fn main = @run { return 1, 1 }")
    compare_order(node, b"type Wrap = rec xs arr 3 @Node",
                  b"fn run cb (fn -> view @Node, @Node) = { let _, _ = cb () }",
                  b"fn main = {\n  var w = @Wrap { xs = arr 3 @Node }\n  @run { w.xs, w.xs[0] }\n}")
    compare_order(node, b"fn first xs arr @Node -> @Node = xs[0]",
                  b"fn main xs arr @Node = { let _ = @first xs }")
    compare_order(node, b'fn first xs arr @Node -> @Node = {\n  let x = xs[0]\n  return x\n}',
                  b"fn main xs arr @Node = { let _ = @first xs }")
    compare_order(node, b"fn pair xs arr @Node -> @Node, int = { xs[0], 1 }",
                  b"fn main xs arr @Node = { let _, _ = @pair xs }")
    for block in (b"xs[0]", b"return xs[0]"):
        compare_order(node, b"fn run cb (fn -> @Node) = { let _ = cb () }",
                      b"fn main xs arr @Node = @run { " + block + b" }")
    compare_order(b"fn take x arr 2 opt link T = { }",
                  b"fn main xs arr arr 2 opt link int = {\n  let n = xs[0]\n  @take n\n}")
    compare_order(node, b"fn take x T = { }", b"fn main xs arr @Node = @take xs[0]")
    compare_order(node, b"type Box T = rec item @Node, n T", b"fn take x @Box T = { }",
                  b"fn main xs arr (@Box @Node) = @take xs[0]")
    compare_order(node, b"fn take x ref @Node = { }", b'fn main xs arr @Node = {\n  var x = xs[0]\n  @take x\n}')
    compare_order(node, b"type Box = rec items arr @Node", b"fn take x arr @Node = { }",
                  b"fn main b @Box = @take b.items")
    compare_order(node, b"fn work x ref @Node = { }",
                  b"fn main = {\n  var xs = arr 1 @Node\n  let _ = spawn cell @work xs[0]\n}")
    compare_order(node, b"fn work a @Node, b cap Memory = { }",
                  b"fn main y cap Memory = {\n  var m = y\n  let xs = arr 1 @Node\n  let _ = spawn cell @work xs[0] (copy ref m)\n}")
    compare_order(b"fn work a arr 1 opt link T, b cap Memory = { }",
                  b"fn main y cap Memory = {\n  let xs = arr 2 arr 1 opt link int\n  var m = y\n  let _ = spawn cell @work xs[0] (copy ref m)\n}")
    compare_order(node, b'fn main xs arr @Node = {\n  let tx, _ = channel @Node\n  let _ = send tx xs[0]\n}')
    compare_order(node, b'fn main xs arr @Node = {\n  let tx, _ = channel @Node\n  select {\n    send tx xs[0] ok => { let _ = ok }\n    default => { }\n  }\n}')
    for kind in (b"cell", b"prog"):
        compare_order(node, b"fn work x @Node = { }",
                      b"fn main xs arr @Node = { let _ = spawn " + kind + b" @work xs[0] }")
    compare_order(node, b'fn main xs arr @Node = {\n  let _, rx = channel cap prog @Node\n  let p = try recv rx\n  let _ = spawn prog p xs[0]\n}')
    compare_order(node, b"type Box = rec item view @Node",
                  b'fn main xs arr 2 @Node = {\n  var ys = buffer @Node\n  let _ = ys.len\n  let _ = @Box { (if true then xs else ys[0..0]) }\n}')
    compare_order(node, b"type Tail = rec inner " + b"opt " * 32 + b"buffer int",
                  b"type Box = rec node @Node, x " + b"opt " * 31 + b"@Tail", b"type Wrap = rec box @Box",
                  b"type Holder = rec m cap Memory, box @Box",
                  b'fn main x cap Memory = {\n  let _ = @Tail { }\n  let w = @Wrap { box = @Box { node = @Node { next = None } } }\n  var m = x\n  let _ = @Holder { box = w.box, m = copy ref m }\n}')
    compare_order(node, b"type Box = rec item @Node", b"fn main xs arr @Node = { let _ = @Box { xs[0] } }")
    compare_order(node, b'fn main xs arr @Node = {\n  var b = buffer @Node\n  push b xs[0]\n}')
    compare_order(node, b'fn main xs arr @Node = {\n  var b = arr 2 @Node\n  b[0] = xs[0]\n}')
    compare_order(node, b'fn main xs arr @Node = {\n  var n = @Node { next = None }\n  let r = ref n\n  r = xs[0]\n}')
    compare_order(b"fn main x arr 2 link link arr arr int = { let _ = x[0] }")
    compare_order(b"fn main x arr 2 link opt slice ref int = { let _ = x[0] }")
    compare_order(b"type Doc = rec bad link slice arr int", b"fn main x @Doc = { let _ = encode x.bad }")
    compare_order(b"type Doc = rec bad opt link arr arr int", b"fn main x @Doc = { let _ = x.bad }")
    compare_order(b"fn main x arr 2 opt link arr arr int = { let _ = x[0] }")
    compare_order(b"fn main x arr 2 opt link arr arr int = { for v in x { let _ = v } }")
    compare_order(b'fn main xs arr 2 opt link int = {\n  var k = 1\n  let _ = xs[{\n    let _ = encode (ref k)\n    0\n  }]\n}')
    compare_site(b"fn main x @Choice = {\n  match x {\n    @A y => { let _ = y }\n    @B => { }\n  }\n}",
                 b"type Choice = enum A x opt link int | B\n")
    compare_order(node, b"fn main y @Node = { let _ = encode y.next }")
    compare_order(node, b"fn main xs arr @Node = {\n  let n = xs[0]\n  let _ = n.next\n}")
    compare_order(node, b"fn main xs arr @Node = { let _ = encode xs[0].next }")
    compare_order(node, b"fn main xs arr @Node = {\n  var n = xs[0]\n  n.next = None\n}")
    compare_order(b"fn main xs arr 2 opt link int = { let _ = xs[0] }")
    compare_order(b"fn main xs buffer 2 opt link int = { for n in xs { let _ = n } }")
    compare_order(b'fn main x opt link int = {\n  match x {\n    Some y => { let _ = y }\n    None => { }\n  }\n}')
    compare_order(node, b"fn main = {\n  var v = Some ({ @Node { next = None }, 1 })\n"
                  b"  let x, _ = try copy ref v\n  let _ = encode x\n}")
    compare_order(node, b"fn main xs arr @Node = {\n  var v = Some ({ xs, 1 })\n"
                  b"  var r = ref v\n  let x, _ = try copy r\n  let _ = encode x\n}")
    compare_order(b'fn main x arr opt link int = {\n  var y = x\n  let r, _, _ = { ref y, Some (ref y), Some ({ 1, "a" }) }\n  let p = if true then ref y else r\n  let _ = encode (copy p)\n}')
    compare_order(b"type List = rec item view opt link int",
                  b"fn main x arr opt link int = {\n  var y = x\n  var z = x\n  let r, _ = { ref y, @List { item = z } }\n  let p = if true then ref y else r\n  let _ = encode (copy p)\n}")
    for other in (b"z[0]", b"Some ({ 1, ref z })", b"Some (Some (ref z))"):
        compare_order(b"fn main x arr opt link int = {\n  var y = x\n  var z = x\n  let r, _ = { ref y, "
                      + other + b" }\n  let p = if true then ref y else r\n  let _ = encode (copy p)\n}")
    box = b"type Box T = rec item T"
    compare_order(box, b'fn main x arr opt link int = {\n  var y = x\n  let q = @Box { item = ref y }\n  let r, _ = { ref y, q }\n  let p = if true then ref y else r\n  let _ = encode (copy p)\n}')
    compare_order(node, box, b'fn main = {\n  var n = @Node { next = None }\n  let c = @Box { item = Some ({ ref n, @Node { next = None } }) }\n  let b = c\n  let x, _ = try b.item\n  let _ = encode x\n}')
    compare_order(node, box, b'fn main xs arr @Node = {\n  let b = @Box { item = Some ({ xs, 1 }) }\n  let x, _ = try b.item\n  let _ = encode x\n}')
    compare_order(node, box, b'fn main = {\n  var n = @Node { next = None }\n  let b = @Box { item = Some ({ ref n, @Node { next = None } }) }\n  let x, _ = { try b.item }\n  let _ = encode x\n}')
    compare_order(node, box, b'fn main = {\n  let b = @Box { item = Some ({ @Node { next = None }, 1 }) }\n  let x, _ = try (if true then b.item else b.item)\n  let _ = encode x\n}')
    compare_order(box, b'fn main = {\n  var n = 1\n  let b = @Box { item = Some ({ ref n, 1 }) }\n  let _ = encode (Some b.item)\n}')
    compare_order(node, b"type Box T = rec item ref @Node, spare @Node, x T", b"type Wrap T = rec box T",
                  b'fn main m cap Memory = {\n  var n = @Node { next = None }\n  let w = @Wrap { @Box { ref n, @Node { next = None }, Some ({ m, 1 }) } }\n  let _ = encode (if true then w.box else w.box).item\n}')
    for choice in (b"if true then try held else try held", b"select { default => try held }"):
        compare_order(node, b"fn main xs arr @Node = {\n  var n = xs[0]\n"
                      b"  let held = Some ({ ref n, @Node { next = None } })\n"
                      b"  let _, x = " + choice + b"\n  let _ = encode x\n}")
    compare_order(node, b"fn main seed buffer 2 @Node = {\n  var b = seed\n"
                  b"  let r = push b @Node { next = None }\n  let _ = encode r\n}")
    compare_order(node, b"fn main xs arr @Node = {\n  var n = xs[0]\n  let _ = encode (Some (Some (ref n)))\n}")
    compare_order(node, b"fn main xs arr @Node = {\n  var n = xs[0]\n  let _ = encode (Some ({ ref n, 1 }))\n}")
    compare_order(node, b"fn main xs arr @Node = {\n  var n = xs[0]\n"
                  b"  let _ = encode (Some ({ ref n, @Node { next = None } }))\n}")
    compare_order(node, b"fn main xs arr @Node = {\n  var n = xs[0]\n  let r = ref n\n  let _ = encode r\n}")
    compare_order(node, b"fn main y @Node = { let _ = encode (Some ({ Some ({ y, 1 }), 1 })) }")
    compare_order(node, b'fn main = {\n  let k = Some ({ @Node { next = None }, 1 })\n  let x, _ = try k\n  let _ = encode x\n}')
    compare_order(node, b"fn main y @Node = { let _ = encode (if true then { y, 1 } else { y, 1 }) }")
    compare_order(node, b"fn main y @Node = { let _ = encode (Some ({ 1, y })) }")
    compare_order(node, b"fn main xs arr @Node = { for x in xs { let _ = encode x } }")
    compare_order(node, b"fn main y opt @Node = { if let x = y then { let _ = encode x } }")
    compare_order(node, b'fn main y opt @Node = {\n  match y {\n    Some x => { let _ = encode x }\n    None => { }\n  }\n}')
    compare_order(node, b"fn main y @Node = { let _ = encode (Some y) }")
    compare_order(node, b'fn main = {\n  let y = Some @Node { next = None }\n  let x = try y\n  let _ = encode x\n}')
    compare_order(node, b'fn main y @Node = {\n  let x, _ = { y, 1 }\n  let _ = encode x\n}')
    compare_order(node, b'fn main xs arr @Node = {\n  let x, _ = if true then { xs[0], 1 } else { @Node { next = None }, 1 }\n  let _ = encode x\n}')
    compare_order(b"type Bag = rec xs arr opt link int", b"fn main x @Bag = { let _ = encode x.xs }")
    compare_order(b"type Node = rec next opt link int", b"fn main xs arr @Node = { let _ = encode xs[0] }")
    compare_order(b"fn main x opt link int = { let _ = encode (if true then x else x) }")
    compare_order(b'fn main x opt link int = {\n  let _ = encode (match 0 {\n    0 => x\n    _ => x\n  })\n}')
    compare_order(b"fn main x opt link int = { let _ = encode (select { default => x }) }")
    for ty in (b"str", b"cap Memory", b"opt cap Memory", b"wchan int", b"arr cap Memory",
               b"arr 17 cap Memory", b"arr 2 str"):
        compare_order(b"fn main x " + ty + b" = { let _ = encode x }")
        compare_order(b"fn main x " + ty + b" = {\n  var b = arr 64 byte\n  store b 0 x\n}")
    compare_order(b"fn main x arr byte = {\n  var b = arr 64 byte\n  store b 0 x\n}")
    compare_order(b"fn helper x T = { let _ = encode x }", b"fn main x cap Memory = @helper x")
    compare_order(b"fn take -> opt str = None", b"fn main = {\n  let _, _ = channel str 1\n  let _ = @take ()\n}")
    compare_order(b"fn take cb (fn -> opt str) -> opt str = cb ()",
                  b'fn main = { let _ = @take { decode str "x" } }')
    compare_order(b"fn take -> opt str = loop { }", b"fn main = { let _ = @take () }")
    compare_order(b'fn main = { let _ = decode link arr arr int "x" }')
    compare_order(b'fn main = {\n  let _ = decode link arr arr int {\n    let _, _ = channel str 1\n    "x"\n  }\n}')
    for ty in (b"str", b"int"):
        compare_order(b'fn main = {\n  let _ = {\n    let _, _ = channel str 1\n    decode ' + ty + b' "x"\n  }\n}')
    compare_order(b'fn main = {\n  let _ = if true then {\n    let _, _ = channel str 1\n    decode str "x"\n  } else None\n}')
    compare_order(b'fn main = {\n  let _ = load int {\n    let _, _ = channel str 1\n    ""\n  } {\n    let _ = decode str ""\n    0\n  }\n}')
    compare_order(b'fn main = {\n  let _ = {\n    let _, _ = channel str 1\n    "x"\n  }[{\n    let _ = decode str ""\n    0\n  }]\n}')
    compare_order(b'fn main = {\n  var xs = arr 1 buffer 1 int\n  push xs[{\n    let _, _ = channel str 1\n    0\n  }] {\n    let _ = decode str "x"\n    1\n  }\n}')
    compare_order(b"type Mapped = rec mem cap Memory, bytes view byte in mem",
                  b'fn main m cap Memory = {\n  if let v = map m then {\n    let _ = @Mapped { mem = {\n      let _, _ = channel str 1\n      m\n    }, bytes = {\n      let _ = decode str "x"\n      v\n    } }\n  }\n}')
    compare_order(b'type Row = rec y int, xs arr byte',
                  b'fn main data arr byte = {\n  let _ = @Row { xs = {\n    let _, _ = channel str 1\n    data\n  }, y = {\n    let _ = decode str "x"\n    1\n  } }\n}')
    compare_order(b'fn main = {\n  let tx, rx = channel int\n  select {\n    recv rx _ => { let _, _ = channel str 1 }\n    send tx {\n      let _ = decode str "x"\n      1\n    } _ => { }\n  }\n}')
    compare_order(b'fn helper = { let _ = decode str "x" }',
                  b"fn main = {\n  let _, _ = channel str 1\n  @helper ()\n}")
    compare_order(b"fn helper x T = { let _, _ = channel T 1 }", b'fn main = @helper "a"')
    compare_order(b"global init int = {\n  let _, _ = channel str 1\n  1\n}",
                  b"fn main = { let _ = @init }")
    compare_order(b"fn main = {\n  let _, _ = channel str 1\n  let _ = !1\n}")

    generic = b"type Inner T = rec tx wchan T"
    compare_order(generic, b"fn main x @Inner str = { }")
    for ty in (b"str", b"view int"):
        compare_order(generic, b"fn create x T -> @Inner T = { loop { } }", b"fn take x @Inner T = { }",
                      b"fn main x " + ty + b" = @take (@create x)")
    compare_order(generic, b"fn main x wchan @Inner str = { }")
    create = b"fn create x T -> @Inner T = { loop { } }"
    take = b"fn take x @Inner T = { }"
    compare_order(generic, create, take, b"global g opt @Inner (arr 17 cap Memory)",
                  b'fn main x str = {\n  @take (@create x)\n  let _ = @g\n}')
    compare_order(generic, create, take, b'global g int = {\n  @take (@create "g")\n  1\n}',
                  b'fn main x str = {\n  let _ = @g\n  @take (@create x)\n}')
    compare_order(generic, create, take, b'fn left = @take (@create "a")', b'fn right = @take (@create "b")',
                  b"fn child = @right ()", b'fn helper = {\n  @left ()\n  @right ()\n}',
                  b'fn main = {\n  let _ = prog @child\n  @helper ()\n}')
    other = b"fn other x @Inner str = { }"
    compare_order(generic, create, take, b"type Box = rec v @Inner (arr 17 cap Memory)",
                  b"fn other x opt @Box = { }", b'fn main x str = {\n  @other None\n  @take (@create x)\n}')
    alias = b"type BoxRef = ref @Inner str"
    compare_order(generic, alias, b"fn other x opt @BoxRef = { }", b"fn main = @other None")
    compare_order(generic, alias, b"global g opt @BoxRef", b"fn main = { let _ = @g }")
    compare_order(generic, alias, b"fn child x opt @BoxRef = { }", b"fn main = { let _ = prog @child }")
    compare_order(generic, create, other, b"fn main x str = {\n  let a = @create x\n  @other a\n}")
    compare_order(generic, create, other, b"fn main x str = @other (@create x)")
    compare_order(generic, b"fn child x @Inner str = { }", b"fn main = { let _ = prog @child }")
    compare_order(generic, create, take, b'fn child = @take (@create "a")', b'fn helper = @take (@create "a")',
                  b"fn main = {\n  let _ = prog @child\n  @helper ()\n}")
    compare_order(b"type Inner T = rec x arr T", b"fn helper x @Inner (arr int) = { }",
                  b"fn main x @Inner (arr int) = @helper x")
    for payload in (b"obj T", b"obj opt T"):
        compare_order(b"fn pair -> arr int, bool = { loop { } }", b"fn show tx wchan T = { }",
                      b"fn relay x T = {\n  let tx, _ = channel " + payload + b" 1\n  @show tx\n}",
                      b"fn main = @relay (@pair ())")
    for container in (b"slice", b"buffer"):
        compare_order(b"fn pair -> arr int, bool = { loop { } }", b"fn show ys " + container + b" T = { }",
                      b"fn relay x T = @show (buffer T)", b"fn main = @relay (@pair ())")
    for message in (b"str", b"arr 17 cap Memory"):
        compare_order(b"type Box T = rec value T", b"fn pair -> wchan " + message + b", bool = { loop { } }",
                      b"fn take x @Box T = { }", b'fn main = @take @Box { @pair () }')
    compare_order(b"fn take x T, cb (fn arr T) = cb (loop { })", b"fn main x arr int = @take x { }")
    compare_order(b"fn take cb (fn arr arr int) = cb (loop { })", b"fn main = @take { }")
    compare_order(b"fn ignore x T, cb (fn (fn arr arr T)) = { }", b"fn main = @ignore 1 { it (loop { }) }")
    compare_order(b"fn ignore x T, cb (fn (fn opt T), opt T) = { }", b'fn main = @ignore "x" { f v => f v }')
    compare_order(b"fn ignore x T, cb (fn (fn -> slice T)) = { }", b'fn main = @ignore "x" { let _ = (it ()).len }')
    compare_order(b'fn main = { if Some "x" then { } }')
    compare_order(b'fn main = { let _ = try Some "x" }')
    compare_order(b"fn give x T -> opt T = { loop { } }", b'fn main = { let _ = try @give "x" }')
    compare_order(b"fn ignore x T, cb (fn opt T) = { }", b'fn main = @ignore "x" { let _ = try it }')
    compare_order(b"fn ignore x T, cb (fn rchan T) = { }", b'fn main = @ignore "x" { let _ = try recv it }')
    compare_order(b"fn ignore x T, cb (fn opt T) = { }", b'fn main = @ignore "x" { let _, _ = { try it, 0 } }')
    compare_order(b"fn ignore x T, cb (fn (fn T), opt T) = { }", b'fn main = @ignore "x" { f v => f (try v) }')
    compare_order(b"fn take x T = { }", b"fn ignore x T, cb (fn opt T) = { }",
                  b'fn main = @ignore "x" { let _ = spawn coro @take (try it) }')
    compare_order(b"fn ignore x T, cb (fn opt T) = { }", b'fn main = @ignore "x" { let _ = try { it } }')
    pair = b"fn ignore x T, cb (fn wchan slice T, slice T) = { }"
    compare_order(pair, b'fn main = @ignore "x" { tx v => try send tx v }')
    compare_order(pair, b'fn main = @ignore "x" { tx v => select { send tx v _ => { } } }')
    compare_order(b"persist doc opt link arr arr int", pair, b'fn main = @ignore "x" { tx v =>\n  select {\n    default => { let _ = @doc }\n    send tx v _ => { }\n  }\n}')
    compare_order(b"fn take x T -> slice T = { loop { } }", b'fn main = { let _ = (@take "x").len }')
    compare_order(b"fn take x T, cb (fn -> slice T) = { let _ = (cb ()).len }", b'fn main = @take "x" { loop { } }')
    compare_order(b"fn ignore x T, cb (fn wchan opt T) = { }", b'fn main = @ignore "x" { try send it (loop { }) }')
    compare_order(b"fn ignore x T, cb (fn wchan opt T, T) = { }", b'fn main = @ignore "x" { tx v => select { send tx v _ => { } } }')
    compare_order(b"persist bad opt link obj str", b"fn ignore x T, cb (fn opt T) = { }",
                  b'fn main = @ignore "x" {\n  match if @bad then it else it {\n    None => { }\n    _ => { }\n  }\n}')
    sender = b"fn ignore x T, cb (fn wchan arr T) = { }"
    compare_order(sender, b"fn main x arr int = @ignore x { try send it (loop { }) }")
    compare_order(sender, b"fn main x arr int = @ignore x { select { send it (loop { }) _ => { } } }")
    channel_arg = b"fn ignore x T, cb (fn rchan slice T) = { }"
    compare_order(channel_arg, b"fn main x str = @ignore x { for v in it { let _ = v.len } }")
    compare_order(channel_arg, b"fn main x str = @ignore x { select { recv it _ => { } } }")
    compare_order(b"fn ignore x T, cb (fn opt T) = { }",
                  b'fn main = @ignore "x" { if let v = it then { let _ = v.len } }')
    ignored = b"fn ignore x T, cb (fn slice T) = { }"
    compare_order(b"persist doc opt link arr arr int", ignored,
                  b'fn main = @ignore "x" { let _ = (if true then it else if @doc then it else it).len }')
    compare_order(b"persist doc opt link arr arr int", ignored,
                  b'fn main = @ignore "x" {\n  let _ = (match 0 {\n    0 => it\n    _ => if @doc then it else it\n  }).len\n}')
    compare_order(ignored, b'fn main = @ignore "x" {\n  let _, rx = channel opt link arr arr int\n  let _ = (select {\n    default => it\n    recv rx _ => it\n  }).len\n}')
    compare_order(ignored, b'fn main = @ignore "x" { let _ = (select { default => it }).len }')
    compare_order(b"fn ignore x T, cb (fn slice T -> slice T) = { }", b'fn main = @ignore "x" { return it }')
    compare_order(ignored, b'fn main = @ignore "x" { let _ = (copy it).len }')
    compare_order(ignored, b'fn main = @ignore "x" { let _ = { it }.len }')
    compare_order(ignored, b'fn main = @ignore "x" { let _ = (if true then it else it).len }')
    compare_order(ignored, b"fn take x T = { }", b'fn main = @ignore "x" { @take it }')
    compare_order(b"fn ignore cb (fn) = { }", b"fn take x arr arr int = { }",
                  b"fn main = @ignore { @take (loop { }) }")
    compare_order(b"fn ignore x T, cb (fn arr T) = { }", b"fn main x arr int = @ignore x { let _ = it.len }")
    compare_order(b"fn ignore x T, cb (fn slice T) = { }", b"fn main x str = @ignore x { let _ = it }")
    for param in (b"arr arr int", b"slice obj int"):
        compare_order(b"fn ignore cb (fn " + param + b") = { }", b"fn main = @ignore { }")
    compare_order(b"fn pair -> wchan str, arr arr int = { loop { } }", b"fn take x T = { }",
                  b"fn main = @take (@pair ())")
    compare_order(b"fn pair -> view int, bool = { loop { } }", b"fn show tx wchan T = { }",
                  b"fn relay x T = {\n  let tx, _ = channel T 1\n  @show tx\n}",
                  b"fn main = @relay (@pair ())")
    entry = b"fn main x @Box = { }"
    for arg in (b"str", b"(arr 17 cap Memory)", b"(arr cap Memory)"):
        compare_order(generic, b"type Box = rec value @Inner " + arg, entry)
    compare_order(generic, b"type Box = rec value ref @Inner str", entry)
    compare_order(generic, b"type Outer T = rec x int", b"type Box = rec x @Outer (@Inner str)", entry)
    compare_order(generic, b"type Outer T = rec x @Inner str", b"type Box = rec x @Outer int", entry)
    compare_order(generic, b"type Outer T = rec x @Inner str, tx wchan T",
                  b"type Box = rec x @Outer (arr 17 cap Memory)", entry)
    compare_order(generic, b"type Left T = rec x @Inner str",
                  b"type Right T = rec x @Inner (arr 17 cap Memory)",
                  b"type Box = rec a @Left int, b @Right int", entry)
    for outer in (b"rec x @Inner str", b"ref @Inner str"):
        compare_order(generic, b"type Outer = " + outer,
                      b"type Box = rec x @Outer, z @Inner (arr 17 cap Memory)", entry)
    compare_order(generic, b"type Outer T = rec x @Inner str", b"type Wrap = ref @Outer int",
                  b"type Box = rec x @Wrap, z @Inner (arr 17 cap Memory)", entry)
    compare_order(generic, b"type Outer T = rec x @Inner str, tx wchan T",
                  b"type Box = rec x @Outer (@Outer (arr 17 cap Memory))", entry)
    compare_order(generic, b"type Outer T = rec x @Inner str", b"type Wrap = ref @Outer int",
                  b"type Box = rec x @Wrap", entry)
    for wrapper in (b"", b"ref "):
        compare_order(b"type Outer T = rec x ref @Outer str, tx wchan T",
                      b"type Box = rec x " + wrapper + b"@Outer str", entry)
    compare_order(generic, b"type Outer T = rec x @Inner T", b"type Box = rec x @Outer str", entry)
    compare_order(generic, b"type Box = rec x @Inner str, tx wchan arr 17 cap Memory", entry)

    # The first field caches Inner. The second reaches depth 65.
    layers = b"arr 1 " * 32
    for leaf in (b"cap Memory", b"ref int", b"opened int"):
        compare_order(b"type Inner = rec y " + layers + leaf,
                      b"type Box = rec mid @Inner, tx wchan " + layers + b"@Inner", entry)

    # Blame the repeated declaration, whichever side was reached first.
    for form in (b"packed", b"opt"):
        one = b"\x01type One = " + form + b" @Two\n"
        two = b"\x01type Two = " + form + b" @One\n"
        cycle = group(member(b"One", one, (b"Two", bytes(32))), member(b"Two", two, (b"One", bytes(32))))
        for index, name in enumerate((b"One", b"Two")):
            selector = b"\x05" + digest(cycle) + struct.pack("<I", index)
            main = b"\x01fn main x @" + name + b" = { }\n"
            root = group(member(b"main", main, (name, digest(selector))))
            packet = lex.unit(root, main, selector, cycle, one, two)
            for op in (0xfffffffc, 0xfffffffb, 0xfffffffa):
                test.exchange(peer, struct.pack("<I", op) + digest(root) + packet, 0, "E025 " + name.decode() + ":0 ")

    inline = b"\x01type Bad = rec next @Bad\n"
    cycle = group(member(b"Bad", inline, (b"Bad", bytes(32))))
    main = b"\x01fn main x @Bad = { }\n"
    root = group(member(b"main", main, (b"Bad", digest(cycle))))
    packet = lex.unit(root, main, cycle, inline)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, "E025 Bad:0 ")

    for initializer, dependency in (
            (b"{\n  yield ()\n  1\n}", b""),
            (b"{\n  let tx, _ = channel int\n  try send tx 1\n  1\n}", b""),
            (b"{\n  let _, rx = channel int\n  try recv rx\n}", b""),
            (b"{\n  let _, rx = channel int\n  for i in rx { let _ = i }\n  1\n}", b""),
            (b"select { until 0 => 1 }", b""),
            (b"{\n  let _ = await spawn coro @get\n  1\n}", b"fn get -> int = 1\n"),
            (b"{\n  let _ = spawn cell @idle\n  1\n}", b"fn idle = { }\n"),
            (b"{\n  let _ = spawn prog @idle ()\n  1\n}", b"fn idle = { }\n"),
            (b"@get ()", b"fn get -> int = {\n  yield ()\n  1\n}\n"),
            (b"@invoke {\n  yield ()\n  1\n}", b"fn invoke f (fn -> int) -> int = f ()\n")):
        compare_site(b"fn main = { let _ = @init }", b"global init int = " + initializer + b"\n",
                     "global initializer suspends", dependency)

    for source in (
            b"fn main = { true }",
            b"fn main x str = { x[0] = 1 }",
            b'fn main = { bedrock "x" }',
            b'fn main = {\n  let _ = 1\n  bedrock "x"\n}',
            b'fn main = { bedrock (1 + true) }',
            b'fn main = { bedrock (binary "x") }',
            b"fn main = { let _ = objref 1 }",
            b"fn main = {\n  let _ = 1\n  let _ = openobj 1\n}",
            b"fn main = {\n  let _ = 1\n  let _ = try 1\n}",
            b"fn main = {\n  let _ = 1\n  let _ = copy 1\n}",
            b"fn main = {\n  let _ = 1\n  let _ = ref 1\n}",
            b"fn main = {\n  let _ = 1\n  break\n}",
            b"fn main = {\n  let _ = 1\n  continue\n}",
            b"fn main = {\n  let _ = 1\n  return 1\n}",
            b"fn main = {\n  let _ = 1\n  let _ = 2\n  if 1 then { }\n}",
            b"fn main = {\n  let _ = 1\n  true\n  let _ = 2\n}",
            b"fn main = {\n  let _ = 1\n  if true then {\n    let _ = 2\n    true\n  }\n}",
            b"fn main = {\n  let x = 1\n  true\n}",
            b"fn main = {\n  let _ = 1\n  let x = 2\n  let _ = 3\n}",
            b"fn main = {\n  let x = 1\n  let x = 2\n  let _ = x\n}",
            b"fn main = {\n  let _ = 1\n  for i in 0..2 { }\n}",
            b"fn main x int = {\n  let _ = x\n  x = 2\n}",
            b"fn main = {\n  var x = 1\n  x = true\n  let _ = x\n}",
            b"fn main = {\n  let _ = 1\n  let _ = memsize 0\n}",
            b"fn main = {\n  let _ = 1\n  let _ = memsize ()\n}"):
        compare_site(source)
    compare_site(b"fn main = @helper { }", b"fn helper f (fn) = { f = 1 }\n")
    compare_site(b"fn main = @helper None", b"fn helper f opt (fn) = { if f then f = 1 }\n")
    for target in (b"1 + true", b"byte 256", b"1"):
        compare_site(b"fn main = { " + target + b" = 0 }")
    for tail in (b"&& int true", b"|| ref 1", b"&& memsize ()"):
        compare_site(b"fn main = { let _ = 9223372036854775808 " + tail + b" }")
    for op in (b"+", b"==", b"&&"):
        compare_site(b"fn main x @Bag = { let _ = x.xs " + op + b" x.old[0..1] }",
                     b"type Bag = rec xs slice int, old arr 3 int deprecated\n")
    for expr in (b"-x.old[0..1]", b"!x.old[0..1]", b"int x.old[0..1]",
                 b"x.old[0..1] + 1", b"1 + x.old[0..1]",
                 b"x.old[0..1] && true", b"true && x.old[0..1]"):
        compare_site(b"fn main x @Bag = { let _ = " + expr + b" }",
                     b"type Bag = rec old arr 3 int deprecated\n")
    compare_site(b"fn main x @Bag = { for i in x.old[0..1]..2 { let _ = i } }",
                 b"type Bag = rec old arr 3 int deprecated\n")
    compare_site(b'fn main x @Bag = { let _ = "a"[x.old[0..1]] }',
                 b"type Bag = rec old arr 3 int deprecated\n")
    compare_site(b"fn main x int = { x = 1 }")
    compare_site(b"fn main = { let _ = @Bag { 1 + true, 0 } }",
                 b"type Bag = rec fresh int, old int deprecated\n")
    compare_site(b"fn main x str = { let _ = x[true..ref 1] }")
    compare_site(b"fn main x str = { let _ = x[true..1] }")
    compare_site(b"fn main = { for i in true..ref 1 { let _ = i } }")
    compare_site(b"fn main = @helper { }", b"fn helper x (fn) = { let _ = binary x }\n")
    compare_site(b"fn main = { let _ = bool 1 }")
    compare_site(b"fn main = { let _ = str 1 }")
    compare_site(b"fn main = { let _ = binary None }")
    for name in (b"memsize", b"print", b"drop", b"byte", b"arr", b"prog", b"bool", b"Some"):
        compare_site(b"fn main = { let _ = binary " + name + b" }")
        compare_site(b"fn main = { let _ = " + name + b" }")
    compare_site(b"fn main = { let _ = binary @On }", b"type Mode = enum Off | On v int\n")
    compare_site(b"fn main = { let _ = binary @Off }", b"type Mode T = enum Off | On v T\n")
    compare_site(b"fn main = { let _ = binary @Off }", b"type Mode = enum Off | On v int\n")
    compare_site(b"fn main = { let _ = binary @helper }", b"fn helper = { }\n")
    compare_site(b"fn main = { let _ = binary @Bag }", b"type Bag = rec n int\n")
    for decl in (b"global key int = true", b"global key bool = 1", b"global key int = 1"):
        compare_site(b"fn main = { let _ = binary @key }", decl + b"\n")
    compare_site(b"fn main = { let _ = binary @key }", b"global key cap prog0\n")
    compare_site(b"fn main = {\n  let _ = 0\n  let _ = binary @key\n}", b"global key int = 1\n")
    compare_site(b"fn main = {\n  let x = 1\n  let _ = x\n  let _ = binary @key\n}",
                 b"global key int = {\n  let x = 1\n  x\n}\n")
    compare_site(b"fn main = { let _ = binary @key }", b"global key int = { return 1 }\n")
    for first in (b"print", b"0"):
        compare_site(b"fn main = { let _ = binary @key }",
                     b"global key int = {\n  let _ = " + first + b"\n  @val\n}\n",
                     dependency=b"global val int = true\n")
    compare_site(b"fn main = { let _ = binary @key }", b"global key int = @a\n",
                 dependency=b"global a int = true\n")
    compare_site(b"fn main = { let _ = binary @key }", b"global key int = 1 + true + @a\n",
                 dependency=b"global a int = true\n")
    compare_site(b"fn main = { let _ = binary @PIN }", b"const PIN bool = @foo\n",
                 dependency=b"global foo bool = true\n")
    for value in (b"true", b"!false", b"1 == 1", b"1 / 0 == 1", b"1"):
        compare_site(b"fn main = { let _ = binary @PIN }", b"const PIN bool = " + value + b"\n")
    for expr in (b"1 / 0 == 0", b"1 % 0 == 0", b"9223372036854775807 + 1 == 0",
                 b"-(-9223372036854775807 - 1) == 0"):
        compare_site(b"fn main = { let _ = @FLAG }", b"const FLAG bool = " + expr + b"\n")
    compare_site(b"fn main = { let _ = @PIN }", b"const PIN bool = @Z == -1\n",
                 dependency=b"const Z byte = 0\n")
    compare_site(b"fn main = { let _ = binary @PIN }", b"const PIN bool = @Z == 255 + 1\n",
                 dependency=b"const Z byte = 0\n")
    compare_site(b"fn main = { let _ = binary @PIN }", b"const PIN bool = -@Z == 0\n",
                 dependency=b"const Z i8 = -128\n")
    compare_site(b"fn main = {\n  let _ = @PIN\n  let _ = binary print\n}",
                 b"const PIN bool = !1\n")
    compare_site(b"fn main = {\n  let _ = @key\n  let _ = binary print\n}",
                 b"global key int = true\n")
    compare_site(b"fn main = { let _ = binary @FLAG }", b"const FLAG bool = 128@pair == 1\n",
                 dependency=b"const pair byte = 2\n")
    for prefix in (b"", b"binary "):
        compare_site(b"fn main = { let _ = " + prefix + b"@pin }", b"const pin bool = 1 / 0 == 0\n")
    compare_site(b"fn main = { let _ = 1@pin }", b"global pin bool = 1\n")
    first = b"\x01const A bool = 1 / 0 == 0\n"
    second = b"\x01const B bool = !1\n"
    ag, bg = group(member(b"A", first)), group(member(b"B", second))
    key = b"\x01global key bool = @B\n"
    kg = group(member(b"key", key, (b"B", digest(bg))))
    for tail in (b"", b"  let _ = binary print\n"):
        source = b"\x01fn main = {\n  let _ = @key\n  let _ = @A\n" + tail + b"}\n"
        root = group(member(b"main", source, (b"A", digest(ag)), (b"key", digest(kg))))
        data = lex.unit(root, source, ag, first, kg, key, bg, second)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + data, 0, "E008 B:1 ")
    for prefix in (b"", b"binary "):
        compare_site(b"fn main = { let _ = " + prefix + b"@PIN }", b'const PIN bool = { panic "x" }\n')
        compare_site(b"fn main = { let _ = " + prefix + b"@A }", b"const A bool = @B\n",
                     dependency=b"const B bool = !1\n")
    for expr in (b"!false", b"1 == 1", b"1 / 0 == 0"):
        compare_site(b"fn main = { let _ = 1@pin }", b"const pin bool = " + expr + b"\n")
    a, b = b"\x01const A bool = @B\n", b"\x01const B bool = @A\n"
    pair = group(member(b"A", a, (b"B", bytes(32))), member(b"B", b, (b"A", bytes(32))))
    for index, key in enumerate((b"A", b"B")):
        selector = b"\x05" + digest(pair) + struct.pack("<I", index)
        for prefix in (b"", b"binary "):
            source = b"\x01fn main = { let _ = " + prefix + b"@" + key + b" }\n"
            root = group(member(b"main", source, (key, digest(selector))))
            data = lex.unit(root, source, selector, pair, a, b)
            for op in (0xfffffffc, 0xfffffffb, 0xfffffffa):
                test.exchange(peer, struct.pack("<I", op) + digest(root) + data, 0, b"E017 " + key + b":1 ")
    cycle = b"\x01const PIN bool = @PIN\n"
    callee = group(member(b"PIN", cycle, (b"PIN", bytes(32))))
    source = b"\x01fn main = { let _ = binary @PIN }\n"
    root = group(member(b"main", source, (b"PIN", digest(callee))))
    data = lex.unit(root, source, callee, cycle)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + data, 0, "E017 PIN:1 ")
    compare_site(b"fn main = { let _ = 1@pin }", b"const pin bool = false\n")
    compare_site(b"fn main = { let _ = binary @key }", b"global key int\n")
    compare_site(b"fn main = { let _ = @helper }", b"fn helper = { }\n")
    compare_site(b"fn main x str = { let _ = binary x.len }")
    compare_site(b"fn main x str = { let _ = binary x.memsize }")
    compare_site(b"fn main x str = { let _ = binary x }")
    compare_site(b'fn main = { let _ = binary "x" }')
    compare_site(b"fn main = {\n  if true then {\n    let x = 1\n    true\n  }\n}")
    compare_site(b"fn main = { for i in 0..1 { true } }")
    compare_site(b"fn main x u32 = @helper true x", b"fn helper x T, y T = { }\n")
    compare_site(b"fn main x arr u32 = @helper true x", b"fn helper x T, y arr T = { }\n")
    compare_site(b"fn main = @helper true { x => true }",
                 b"fn helper x T, f (fn T -> int) = { let _ = f x }\n")
    compare_site(b"fn main = @helper 1", b"fn helper x T = {\n  let _ = x\n  true\n}\n")
    compare_site(b"fn main = {\n  let _ = 1\n  @helper 1 { let y = 1 }\n}",
                 b"fn helper x T, f (fn) = {\n  let _ = x\n  f ()\n}\n")
    compare_site(b"fn main = {\n  let _ = 1\n  @helper true { x => true }\n}",
                 b"fn helper x T, f (fn T) = f x\n")
    keep = b"\x01fn keep xs arr 1 T -> arr 1 T = xs\n"
    wrapper = group(member(b"keep", keep))
    again = b"\x01fn again x T = @again (@keep x)\n"
    cycle = group(member(b"again", again, (b"again", bytes(32)), (b"keep", digest(wrapper))))
    main = b"\x01fn main = @again (arr 1 bool)\n"
    root = group(member(b"main", main, (b"again", digest(cycle))))
    packet = lex.unit(root, main, cycle, again, wrapper, keep)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, "recursive call")

    again = b"\x01fn again f (fn) = @again { f () }\n"
    cycle = group(member(b"again", again, (b"again", bytes(32))))
    main = b"\x01fn main = @again { }\n"
    root = group(member(b"main", main, (b"again", digest(cycle))))
    packet = lex.unit(root, main, cycle, again)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, "recursive call")

    # All builtin signatures are checked before checking calls.
    clock = b"\x01type MonoTime = int\n"
    binding = group(member(b"MonoTime", clock))
    main = b"\x01fn main x @MonoTime = { let _ = cpuHz () }\n"
    root = group(member(b"main", main, (b"MonoTime", digest(binding))))
    packet = lex.unit(root, main, binding, clock)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0,
                  "expected an integer point for MonoTime")

    for decl, call, error in (
            (b"fn events -> rchan int", b"bool", "wrong builtin signature"),
            (b"fn events -> rchan T", b"bool 0", "wrong number of arguments"),
            (b"fn events -> rchan T", b"str", "E024 main:1 "),
            (b"fn events -> rchan T", b"()", "expected a type")):
        device = b"\x01" + decl + b"\n"
        binding = group(member(b"std.input.events", device))
        main = b"\x01fn main = { let _ = @std.input.events " + call + b" }\n"
        root = group(member(b"main", main, (b"std.input.events", digest(binding))))
        packet = lex.unit(root, main, binding, device)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, error)

    # A literal print reaches every printer declaration, even a generic
    # printer with no instance. A source-only draft has no such effect.
    device = b"\x01fn events -> rchan int\n"
    binding = group(member(b"std.input.events", device))
    printer = b"\x01fn printbool x T = { let _ = @std.input.events bool }\n"
    target = group(member(b"printbool", printer, (b"std.input.events", digest(binding))))
    for body, error in ((b'print "literal"', "wrong builtin signature"),
                        (b'{ let _ = sourceof @printbool }', None)):
        main = b"\x01fn main = " + body + b"\n"
        root = group(member(b"main", main, (b"printbool", digest(target))))
        packet = lex.unit(root, main, target, printer, binding, device)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 1024, error)

    device = b"\x01fn identity -> arr 16 byte\n"
    binding = group(member(b"std.instance.identity", device))
    printer = b"\x01fn printbool x T = { let _ = @std.instance.identity () }\n"
    target = group(member(b"printbool", printer, (b"std.instance.identity", digest(binding))))
    main = b'\x01fn main = print "literal"\n'
    root = group(member(b"main", main, (b"printbool", digest(target))))
    packet = lex.unit(root, main, target, printer, binding, device)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 1024)

    # A matching name on a scalar cannot supply an intrinsic record.
    for name, kind, signature in (
            (b"std.replica.adapt", b"std.replica.Boot", b"fn adapt input rchan @$ -> rchan @$"),
            (b"std.mailbox.packets", b"std.mailbox.Packet", b"fn packets port cap Mailbox -> wchan arr byte, rchan @$")):
        alias = b"\x01type " + kind.split(b".")[-1] + b" = int\n"
        record = group(member(kind, alias))
        device = b"\x01" + signature.replace(b"$", kind) + b"\n"
        target = group(member(name, device, (kind, digest(record))))
        main = b"\x01fn main = { let _ = @" + name + b" 1 }\n"
        root = group(member(b"main", main, (name, digest(target))))
        packet = lex.unit(root, main, target, device, record, alias)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, "wrong builtin signature")

    for name, decl, call, reason in (
            (b"std.instance.open_boot", b"fn open_boot m ref cap Instance, header str, target ref opt prog T -> int",
             b'let _ = @std.instance.open_boot 1 2 3', "wrong builtin signature"),
            (b"std.instance.changes", b"fn changes -> rchan int",
             b'let _ = @std.instance.changes ()', "wrong builtin signature"),
            (b"std.replica.adapt", b"fn adapt input rchan int -> rchan int",
             b'let _ = @std.replica.adapt 1', "wrong builtin signature"),
            (b"std.kvts.next", b"fn next dst str -> int, int",
             b'let _, _ = @std.kvts.next "x"', "wrong builtin signature"),
            (b"std.space.write", b"fn write space cap Space, block int, bytes str -> int",
             b'let _ = @std.space.write 1 2 "x"', "wrong builtin signature"),
            (b"std.display.present", b"fn present d cap Display, k int -> bool",
             b'let _ = @std.display.present 0 0', "wrong builtin signature"),
            (b"std.input.caret", b"fn caret d cap Input, x int -> bool",
             b'let _ = @std.input.caret 0 0', "wrong builtin signature"),
            (b"std.crypto.aes", b"fn aes keys str, data str -> arr 15 byte",
             b'let _ = @std.crypto.aes "a" "b"', "wrong builtin signature"),
            (b"std.mailbox.post", b"fn post output wchan int, message int -> bool",
             b'let _ = @std.mailbox.post 1 2', "wrong builtin signature"),
            (b"std.mailbox.packets", b"fn packets port cap Mailbox -> wchan arr byte, rchan int",
             b'let _ = @std.mailbox.packets 1', "wrong builtin signature"),
            (b"std.blit", b"fn blit dst view byte, src str", b'@std.blit "x" "y"', "incompatible argument"),
            (b"std.blit", b"fn blit dst view byte, src str", b'@std.blit "x"', "wrong number of arguments"),
            (b"std.atomic.load", b"fn load bytes str, off int -> T",
             b'let _ = prog @std.atomic.load', "E008 main:1"),
            (b"std.atomic.load", b"fn load bytes str, off int -> T",
             b'let _ = @std.atomic.load u32 1', "wrong number of arguments"),
            (b"std.atomic.load", b"fn load bytes str, off int -> T",
             b'let _ = @std.atomic.load f32 "abcd" 0', "atomic load takes an integer type"),
            (b"std.atomic.store", b"fn store bytes view byte, off int, v T",
             b'@std.atomic.store (arr 8 byte) 0 true', "atomic operation takes an integer"),
            (b"std.atomic.cas", b"fn cas bytes view byte, off int, old T, new T -> bool",
             b'let _ = @std.atomic.cas (arr 8 byte) 0 true (u32 1)', "incompatible argument"),
            (b"std.atomic.cas", b"fn cas bytes view byte, off int, old T, new T -> bool",
             b'let _ = @std.atomic.cas (arr 8 byte) 0 (loop { }) (u32 1)', "atomic operation takes an integer"),
            (b"std.atomic.fence", b"fn fence -> int", b"@std.atomic.fence ()", "wrong builtin signature")):
        fn = b"\x01" + decl + b"\n"
        binding = group(member(name, fn))
        main = b"\x01fn main = { " + call + b" }\n"
        root = group(member(b"main", main, (name, digest(binding))))
        packet = lex.unit(root, main, binding, fn)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, reason)

    # A mailbox post moves its message just like a channel send.
    device = b"\x01fn post output wchan T, message T -> bool\n"
    binding = group(member(b"std.mailbox.post", device))
    helper = b"\x01fn ignore x T, cb (fn wchan slice T, slice T) = { }\n"
    target = group(member(b"ignore", helper))
    main = b'\x01fn main = @ignore "x" { tx v => let _ = @std.mailbox.post tx v }\n'
    root = group(member(b"main", main, (b"ignore", digest(target)), (b"std.mailbox.post", digest(binding))))
    packet = lex.unit(root, main, target, helper, binding, device)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, "E025 main:1")

    gift = b"\x01fn gift -> cap Any = loop { }\n"
    grant = group(member(b"gift", gift))
    for expr in (b"(@gift ())", b"(Some (@gift ()))"):
        main = b'\x01fn main ch wchan int = { let _ = sendraw ch "x" ' + expr + b' }\n'
        root = group(member(b"main", main, (b"gift", digest(grant))))
        packet = lex.unit(root, main, grant, gift)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0,
                      "expected a Memory or sending handle gift")

    # A constant can mention a record before any other demand for it.
    text = b"\x01type Doc = rec x int, x int\n"
    record = group(member(b"Doc", text))
    decl = b"\x01const FIRST @Doc = @Doc { 1, 2 }\n"
    first = group(member(b"FIRST", decl, (b"Doc", digest(record))))
    main = b"\x01fn main = { let _ = @FIRST }\n"
    root = group(member(b"main", main, (b"FIRST", digest(first))))
    pack = lex.unit(root, main, first, decl, record, text)
    test.exchange(peer, struct.pack("<I", 0xfffffffd) + digest(root) + pack, 0, "duplicate field name")

    compare_order(b"fn take x str = { }", b"fn ignore x T, cb (fn opt T) = { }",
                  b'fn main = @ignore "x" { let _ = spawn cell @take (try it) }')
    compare_order(b"fn worker = { }", b'fn main = {\n  let _ = 1\n  let _ = spawn prog @worker 1\n}')
    compare_order(b"fn worker x byte = { }", b"fn main = { let _ = spawn prog @worker () }")
    compare_order(b"fn worker x byte = { }", b"fn main = { let _ = spawn prog @worker true }")
    for call, worker, reason in (
            (b"prog @worker 1", b"= { }", "this program takes no arguments"),
            (b"prog @worker ()", b"x byte = { }", "a program spawn takes one argument"),
            (b"prog @worker true", b"x byte = { }", "incompatible program argument"),
            (b'prog @worker "bad name"', b"= { }", "invalid cell name"),
            (b"cell @worker", b"-> int = 1", "spawn cell starts a function with no result"),
            (b'cell @worker "bad name"', b"= { }", "invalid cell name"),
            (b'cell @worker ""', b"= { }", "invalid cell name"),
            (b'cell @worker "' + b"a" * 64 + b'"', b"= { }", "invalid cell name"),
            (b"coro @worker", b"x bool = { }", "wrong number of arguments")):
        fn = b"\x01fn worker " + worker + b"\n"
        declaration = group(member(b"worker", fn))
        main = b"\x01fn main = spawn " + call + b"\n"
        root = group(member(b"main", main, (b"worker", digest(declaration))))
        packet = lex.unit(root, main, declaration, fn)
        test.exchange(peer, struct.pack("<I", 0xfffffffb) + digest(root) + packet, 0, reason)

    # A qualified root looks like a field until names are resolved.
    doc = b"\x01persist doc obj int\n"
    target = group(member(b"probe.doc", doc))
    main = b"\x01fn main = { newobj @probe.doc 1 }\n"
    root = group(member(b"probe.main", main, (b"probe.doc", digest(target))))
    packet = lex.unit(root, main, target, doc)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0,
                  "expected a persistent object field")

    for storage, fields, call, reason in (
            (b"global", b"a obj int", b"newobj @doc.a 1", "expected a persistent object field"),
            (b"persist", b"a int", b"let _ = openobj @doc.a", "expected a persistent object field"),
            (b"persist", b"a obj int deprecated", b"let _ = openobj @doc.a", "deprecated field"),
            (b"persist", b"a obj int", b"newobj @doc.a true", "incompatible object initializer"),
            (b"persist", b"a obj int, b obj byte deprecated", b"moveobj @doc.a @doc.b", "incompatible object fields"),
            (b"persist", b"a obj int, b obj int deprecated", b"moveobj @doc.a @doc.b", "deprecated field"),
            (b"persist", b"a obj int", b"let _ = openobj (ref @doc).a", "cannot copy an owned object"),
            (b"persist", b"a obj int, b obj byte", b"moveobj @doc.a @doc.b", "incompatible object fields"),
            (b"persist", b"a obj int, b obj int", b"newobj @doc.a @doc.b", "cannot copy an owned object")):
        record = b"\x01type Doc = rec " + fields + b"\n"
        kind = group(member(b"Doc", record))
        doc = b"\x01" + storage + b" doc @Doc\n"
        declaration = group(member(b"doc", doc, (b"Doc", digest(kind))))
        main = b"\x01fn main = { " + call + b" }\n"
        entry = group(member(b"main", main, (b"doc", digest(declaration))))
        packet = lex.unit(entry, main, declaration, doc, kind, record)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, reason)

    for source, reason in (
            (b"let _ = objref 1", "expected an opened object"),
            (b"newobj 1", "wrong number of arguments"),
            (b"commit ()", "commit takes at least one persistent root"),
            (b"commit 1", "commit takes persistent roots by name"),
            (b"let doc = 1\n  commit doc", "commit takes persistent roots by name"),
            (b"let _ = commit 1", "commit is a statement")):
        body = b"{\n  " + source + b"\n}" if b"\n" in source else b"{ " + source + b" }"
        main = b"\x01fn main = " + body + b"\n"
        root = group(member(b"main", main))
        packet = lex.unit(root, main)
        test.exchange(peer, struct.pack("<I", 0xfffffffb) + digest(root) + packet, 0, reason)
    for decl, target in ((b"global doc int", b"@doc"), (b"persist doc arr 2 int", b"@doc[0]")):
        doc = b"\x01" + decl + b"\n"
        declaration = group(member(b"doc", doc))
        main = b"\x01fn main = { commit " + target + b" }\n"
        root = group(member(b"main", main, (b"doc", digest(declaration))))
        packet = lex.unit(root, main, declaration, doc)
        test.exchange(peer, struct.pack("<I", 0xfffffffb) + digest(root) + packet, 0,
                      "commit takes persistent roots by name")

    # A relative root and a root outside the program can have the
    # same key. Bound roots instead use their bare name and storage.
    for bound in (b"", b" in shared"):
        doc = b"\x01persist k int" + bound + b"\n"
        inner = group(member(b"a.lib.k", doc))
        outer = group(member(b"lib.k", doc))
        main = b"\x01fn main = {\n  let _ = @a.lib.k\n  let _ = @lib.k\n}\n"
        root = group(member(b"a.main", main, (b"a.lib.k", digest(inner)), (b"lib.k", digest(outer))))
        data = digest(root) + lex.unit(root, main, inner, outer, doc)
        for op in (0xfffffffc, 0xfffffffb, 0xfffffffa):
            test.exchange(peer, struct.pack("<I", op) + data, 0, "E033 lib.k:0 ")

    prefix = (b"a" * 64 + b".") * 7
    for length in (510, 511):
        name = b"k" * (length - len(prefix))
        doc = b"\x01persist " + name + b" int\n"
        target = group(member(prefix + name, doc))
        main = b"\x01fn main = {\n  let _ = @" + prefix + name + b"\n}\n"
        root = group(member(b"main", main, (prefix + name, digest(target))))
        data = digest(root) + lex.unit(root, main, target, doc)
        for op in (0xfffffffc, 0xfffffffb, 0xfffffffa):
            packet = struct.pack("<I", op) + data
            if length == 510:
                test.exchange(peer, packet, 1 << 20)
            else:
                test.exchange(peer, packet, 0, "E033 " + (prefix + name).decode() + ":0 ")

    read = b"fn main = { let _ = @doc }"
    for ty in (b"cap prog0", b"ref int", b"view int", b"arr 1 cap Memory", b"opened int",
               b"link int", b"arr 1048488 byte"):
        compare_order(b"persist doc " + ty, read)
    for body in (b"enum#byte Ready#0", b"enum#u32 Ready#1", b"rec data arr 1048480 byte",
                 b"rec field " + b"opt " * 63 + b"int"):
        compare_order(b"type Doc = " + body, b"persist doc @Doc", read)
    names = [f"v{i:02}".encode() for i in range(33)]
    compare_order(*(b"persist " + name + b" arr byte" for name in names),
                  b"fn main = {\n" + b"".join(b"  let _ = @" + name + b"\n" for name in names) + b"}")

    doc = b"\x01persist doc int in " + b"a" * 65 + b"\n"
    declaration = group(member(b"doc", doc))
    main = b"\x01fn main = { let _ = @doc }\n"
    root = group(member(b"main", main, (b"doc", digest(declaration))))
    pack = lex.unit(root, main, declaration, doc)
    test.exchange(peer, struct.pack("<I", 0xfffffffb) + digest(root) + pack, 0,
                  "a storage namespace longer than 64 bytes")

    doc = b"\x01persist doc obj int\n"
    declaration = group(member(b"doc", doc))
    main = b"\x01fn main = {\n  commit @doc\n  let _ = @doc\n}\n"
    root = group(member(b"main", main, (b"doc", digest(declaration))))
    pack = lex.unit(root, main, declaration, doc)
    test.exchange(peer, struct.pack("<I", 0xfffffffb) + digest(root) + pack, 0, "cannot copy an owned object")

    objects, links = [], []
    for i in range(32):
        name = f"v{i:02}".encode()
        doc = b"\x01persist " + name + b" int in " + name + b"\n"
        declaration = group(member(name, doc))
        objects.extend((declaration, doc))
        links.append((name, digest(declaration)))
    main = b"\x01fn main = {\n" + b"".join(b"  let _ = @" + name + b"\n" for name, _ in links) + b"}\n"
    root = group(member(b"main", main, *links))
    pack = lex.unit(root, main, *objects)
    test.exchange(peer, struct.pack("<I", 0xfffffffb) + digest(root) + pack, 0,
                  "more than 31 bound storage namespaces")

    for before, error in ((0, "E008 main:1 "), (31, "E008 main:32 "), (32, "E004 v31:0 ")):
        lines = main.splitlines(keepends=True)
        lines.insert(before + 1, b"  assert 42\n")
        body = b"".join(lines)
        root = group(member(b"main", body, *links))
        data = digest(root) + lex.unit(root, body, *objects)
        for op in (0xfffffffc, 0xfffffffb, 0xfffffffa):
            test.exchange(peer, struct.pack("<I", op) + data, 0, error)

    overlong = b"persist extra int in " + b"a" * 65
    reads = b"".join(b"  let _ = @" + key + b"\n" for key, _ in links)
    compare_order(*(doc[1:-1] for doc in objects[1::2]), overlong,
                  b"fn main = {\n" + reads + b"  let _ = @extra\n}")
    compare_order(overlong, b"fn main = {\n  assert 42\n  let _ = @extra\n}")

    compare_order(overlong, b"type Bad = point int", b"persist later @Bad",
                  b"fn main = {\n  let _ = @extra\n  let _ = @later\n}")
    compare_order(overlong, b"fn child = { }",
                  b"fn main = {\n  assert 42\n  let _ = @extra\n  let _ = prog @child\n}")

    # The parent already needs 32 stores. Naming a separate child
    # cannot postpone that refusal until after the duplicate key.
    doc = b"\x01persist k int\n"
    inner = group(member(b"a.lib.k", doc))
    outer = group(member(b"lib.k", doc))
    main = main[:-2] + b"  let _ = @a.lib.k\n  let _ = @lib.k\n  let _ = prog @child\n}\n"
    for child, error in ((b"\x01fn child = { }\n", "E004 v31:0 "),
                         (b"\x01fn child = { assert 42 }\n", "E008 child:1 ")):
        named = group(member(b"child", child))
        extra = [(b"a.lib.k", digest(inner)), (b"lib.k", digest(outer)), (b"child", digest(named))]
        root = group(member(b"a.main", main, *sorted(links + extra)))
        pack = lex.unit(root, main, *objects, inner, outer, doc, child, named)
        for op in (0xfffffffc, 0xfffffffb, 0xfffffffa):
            test.exchange(peer, struct.pack("<I", op) + digest(root) + pack, 0, error)

    # A named child reads the parent's last store first. Only the
    # executable's demand order identifies the overflowing root.
    child = b"\x01fn child = { let _ = @v31 }\n"
    named = group(member(b"child", child, links[-1]))
    body = b"\x01fn parent = {\n" + b"".join(b"  let _ = @" + key + b"\n" for key, _ in links) + b"}\n"
    parent = group(member(b"parent", body, *links))
    main = b"\x01fn main = {\n  let _ = prog @child\n  @parent ()\n}\n"
    root = group(member(b"main", main, (b"child", digest(named)), (b"parent", digest(parent))))
    data = digest(root) + lex.unit(root, main, parent, body, named, child, *objects)
    for op in (0xfffffffc, 0xfffffffb, 0xfffffffa):
        test.exchange(peer, struct.pack("<I", op) + data, 0, "E004 v31:0 ")

    # Persisted roots use the store's depth and byte budgets. Keep the
    # source itself shallow enough for the parser to accept each member.
    main = b"\x01fn main = { let _ = @probe.doc }\n"
    doc = b"\x01persist doc @probe.Doc\n"
    for body, reason in (
            (b"enum#u32 Empty#0 | Other#0", "duplicate enum tag"),
            (b"enum#byte Empty#0", "only u32 enum tags can persist"),
            (b"rec field " + b"opt " * 63 + b"int", "schema past 4096 bytes or 64 levels"),
            (b"rec\n  " + b",\n  ".join(f"field{i} byte".encode() for i in range(512)),
             "schema past 4096 bytes or 64 levels")):
        text = b"\x01type Doc = " + body + b"\n"
        record = group(member(b"probe.Doc", text))
        target = group(member(b"probe.doc", doc, (b"probe.Doc", digest(record))))
        root = group(member(b"probe.main", main, (b"probe.doc", digest(target))))
        pack = lex.unit(root, main, target, doc, record, text)
        test.exchange(peer, struct.pack("<I", 0xfffffffd) + digest(root) + pack, 0, reason)

    # An earlier link in the path cannot license an inline back edge.
    name = b"probe.Doc"
    child = b"probe.Item"
    inline = b"\x01type Doc = rec child @probe.Doc\n"
    record = group(member(name, inline, (name, bytes(32))))
    linked = b"\x01type Doc = rec next opt link @probe.Item\n"
    back = b"\x01type Item = rec parent @probe.Doc\n"
    pair = group(member(name, linked, (child, bytes(32))), member(child, back, (name, bytes(32))))
    selector = b"\x05" + digest(pair) + bytes(4)
    for entry, objects in ((record, (inline,)), (selector, (pair, linked, back))):
        target = group(member(b"probe.doc", doc, (name, digest(entry))))
        root = group(member(b"probe.main", main, (b"probe.doc", digest(target))))
        pack = lex.unit(root, main, target, doc, entry, *objects)
        test.exchange(peer, struct.pack("<I", 0xfffffffd) + digest(root) + pack, 0,
                      "E004 probe.doc:0 ")
    # The inline back edge fails when the emitter parses the schema.
    # Earlier placement failures take precedence over that late check.
    big = b"\x01persist big arr 1048488 byte\n"
    large = group(member(b"probe.big", big))
    both = b"\x01fn main = {\n  let _ = @probe.doc\n  let _ = @probe.big\n}\n"
    together = group(member(b"probe.main", both, (b"probe.big", digest(large)), (b"probe.doc", digest(target))))
    combined = lex.unit(together, both, target, doc, selector, pair, linked, back, large, big)
    invalid = b"\x01persist doc opt link slice link int\n"
    bad = group(member(b"probe.doc", invalid))
    user = group(member(b"probe.main", main, (b"probe.doc", digest(bad))))
    for op in (0xfffffffc, 0xfffffffb, 0xfffffffa):
        query = struct.pack("<I", op)
        test.exchange(peer, query + digest(root) + pack, 0, "E004 probe.doc:0 ")
        test.exchange(peer, query + digest(together) + combined, 0, "E033 probe.big:0 ")
        test.exchange(peer, query + digest(user) + lex.unit(user, main, bad, invalid), 0, "E004 probe.doc:0 ")

    # Reading the whole record never joins its linked field.
    for payload in (b"arr arr int", b"obj str", b"arr 4294967295 int", b"opt arr 4294967295 byte"):
        hidden = b"\x01type Doc = rec bad opt link " + payload + b"\n"
        record = group(member(name, hidden))
        target = group(member(b"probe.doc", doc, (name, digest(record))))
        root = group(member(b"probe.main", main, (b"probe.doc", digest(target))))
        pack = lex.unit(root, main, target, doc, record, hidden)
        for op in (0xfffffffc, 0xfffffffb, 0xfffffffa):
            test.exchange(peer, struct.pack("<I", op) + digest(root) + pack, 0, "E004 probe.doc:0 ")

    leaf = b"\x01type Leaf = rec n int\n"
    elem = group(member(b"probe.Leaf", leaf))
    for count, valid in ((536870911, True), (536870912, False)):
        hidden = f"\x01type Doc = rec bad opt link arr {count} @probe.Leaf\n".encode()
        record = group(member(name, hidden, (b"probe.Leaf", digest(elem))))
        target = group(member(b"probe.doc", doc, (name, digest(record))))
        root = group(member(b"probe.main", main, (b"probe.doc", digest(target))))
        data = digest(root) + lex.unit(root, main, target, doc, record, hidden, elem, leaf)
        for op in (0xfffffffc, 0xfffffffb, 0xfffffffa):
            test.exchange(peer, struct.pack("<I", op) + data, 1 << 20, None if valid else "E004 probe.doc:0 ")

    # Stored arrays have an eight-byte header, including the last
    # field of a record with a variable-size tail.
    for count, valid in ((4294967280, True), (4294967281, False)):
        tail = f"\x01type Doc = rec head arr {count} byte, tail arr byte\n".encode()
        record = group(member(name, tail))
        target = group(member(b"probe.doc", doc, (name, digest(record))))
        root = group(member(b"probe.main", main, (b"probe.doc", digest(target))))
        data = digest(root) + lex.unit(root, main, target, doc, record, tail)
        for op in (0xfffffffc, 0xfffffffb, 0xfffffffa):
            test.exchange(peer, struct.pack("<I", op) + data, 1 << 20, None if valid else "E004 probe.doc:0 ")

    # Empty tagged variants skip the schema reader's field frame.
    for form, depth, ok in ((b"enum V", 62, True), (b"enum V", 63, False), (b"enum#u32 V#0", 63, True)):
        text = b"\x01type Doc = " + form + b"\n"
        record = group(member(name, text))
        doc = b"\x01persist doc " + b"opt " * depth + b"@probe.Doc\n"
        target = group(member(b"probe.doc", doc, (name, digest(record))))
        root = group(member(b"probe.main", main, (b"probe.doc", digest(target))))
        data = digest(root) + lex.unit(root, main, target, doc, record, text)
        for op in (0xfffffffc, 0xfffffffb, 0xfffffffa):
            test.exchange(peer, struct.pack("<I", op) + data, 1 << 20, None if ok else "E004 probe.doc:0 ")

    # A correct source closure can still have an invalid boot type.
    main = b"\x01fn main x arr @probe.N byte = { }\n"
    for expr, reason in (
            (b"byte = -0 + 3", "integer constant overflow"),
            (b"byte = 255 + 1", "integer constant overflow"),
            (b"int = -9223372036854775808 % -1", "integer constant overflow"),
            (b"u64 = 0xffffffffffffffff * 2", "integer constant overflow"),
            (b"int = 1 / 0", "division by zero"),
            (b"float = 0.0", "incompatible constant initializer"),
            (b"u16 = 1 << 16", "shift exceeds integer width"),
            (b"int = 0", "expected a positive count"),
            (b"int = -1", "expected a positive count"),
            (b"u64 = 0x100000000", "expected a positive count"),
            (b"int = @probe.N", "constant contains itself")):
        decl = b"\x01const N " + expr + b"\n"
        edges = [(b"probe.N", bytes(32))] if b"@" in expr else []
        target = group(member(b"probe.N", decl, *edges))
        root = group(member(b"probe.main", main, (b"probe.N", digest(target))))
        pack = lex.unit(root, main, target, decl)
        test.exchange(peer, struct.pack("<I", 0xfffffffd) + digest(root) + pack, 0, reason)

    unit = b"\x01const scale byte = 255\n"
    unit_group = group(member(b"probe.scale", unit))
    decl = b"\x01const N int = 2@probe.scale\n"
    target = group(member(b"probe.N", decl, (b"probe.scale", digest(unit_group))))
    root = group(member(b"probe.main", main, (b"probe.N", digest(target))))
    pack = lex.unit(root, main, target, decl, unit_group, unit)
    test.exchange(peer, struct.pack("<I", 0xfffffffd) + digest(root) + pack, 0, "integer constant overflow")

    # A point has a numeric representation but cannot be a scale.
    span = b"\x01type Span = int\n"
    span_group = group(member(b"probe.Span", span))
    point = b"\x01type Pos = point @probe.Span\n"
    point_group = group(member(b"probe.Pos", point, (b"probe.Span", digest(span_group))))
    unit = b"\x01const p @probe.Pos = 2\n"
    unit_group = group(member(b"probe.p", unit, (b"probe.Pos", digest(point_group))))
    decl = b"\x01const N @probe.Pos = 3@probe.p\n"
    target = group(member(b"probe.N", decl, (b"probe.Pos", digest(point_group)),
                          (b"probe.p", digest(unit_group))))
    root = group(member(b"probe.main", main, (b"probe.N", digest(target))))
    pack = lex.unit(root, main, target, decl, point_group, point, unit_group, unit, span_group, span)
    test.exchange(peer, struct.pack("<I", 0xfffffffd) + digest(root) + pack, 0, "a point is not a unit")

    for count, scalar, reason in ((2, b"byte", "integer constant overflow"),
                                  (63, b"Size", "definitions nest deeper than 64"),
                                  (63, b"int", "definitions nest deeper than 64"),
                                  (64, b"int", "definitions nest deeper than 64")):
        objects = []
        for i in range(count):
            key = f"probe.N{i}".encode()
            if i == 0 and scalar == b"Size":
                text = b"\x01type Size = int\n"
                size = group(member(b"probe.Size", text))
                objects.extend((size, text))
                expr = b"@probe.Size = 1"
                edges = [(b"probe.Size", digest(size))]
            elif i == 0:
                expr = b"u16 = 256" if scalar == b"byte" else b"int = 1"
                edges = []
            else:
                prev = f"probe.N{i - 1}".encode()
                expr = (b"int" if scalar == b"Size" else scalar) + b" = @" + prev
                edges = [(prev, digest(dep))]
            decl = b"\x01const " + key[6:] + b" " + expr + b"\n"
            dep = group(member(key, decl, *edges))
            objects.extend((dep, decl))
        if count == 64:
            # A source-only or named child cannot precompute N0 for
            # the executable, even when its body references N0.
            job = b"\x01type Job = rec data arr @probe.N63 byte\n"
            job_group = group(member(b"probe.Job", job, (key, digest(dep))))
            queue = b"\x01type Queue = wchan @probe.Job\n"
            queue_group = group(member(b"probe.Queue", queue, (b"probe.Job", digest(job_group))))
            warm = b"\x01fn warm = { let _ = @probe.N0 }\n"
            warm_group = group(member(b"probe.warm", warm, (b"probe.N0", digest(objects[0]))))
            for op in (b"sourceof", b"prog"):
                main = b"\x01fn main x @probe.Queue = { let _ = " + op + b" @probe.warm }\n"
                root = group(member(b"probe.main", main, (b"probe.Queue", digest(queue_group)),
                                    (b"probe.warm", digest(warm_group))))
                pack = lex.unit(root, main, queue_group, queue, warm_group, warm, job_group, job, *objects)
                test.exchange(peer, struct.pack("<I", 0xfffffffd) + digest(root) + pack, 0, reason)

            # The complete program warms N0 before checking Cold. The
            # executable skips child's body and reaches depth 65.
            parts = list(objects)
            targets = {b"N0": objects[0], b"N63": dep}
            for name, text, refs in (
                    (b"Cold", b"type Cold = arr @probe.N63 byte", (b"N63",)),
                    (b"warm", b"fn warm x arr @probe.N0 byte = { }", (b"N0",)),
                    (b"child", b"fn child = { let _ = prog @probe.warm }", (b"warm",)),
                    (b"cold", b"fn cold x @probe.Cold = { }", (b"Cold",)),
                    (b"helper", b"fn helper = { let _ = prog @probe.cold }", (b"cold",)),
                    (b"main", b"fn main = {\n  let _ = prog @probe.child\n  @probe.helper ()\n}", (b"child", b"helper"))):
                source = b"\x01" + text + b"\n"
                edges = [(b"probe." + ref, digest(targets[ref])) for ref in refs]
                targets[name] = group(member(b"probe." + name, source, *edges))
                parts.extend((targets[name], source))
            root = targets[b"main"]
            test.exchange(peer, struct.pack("<I", 0xfffffffa) + digest(root) + lex.unit(*parts[-2:], *parts[:-2]), 0, reason)
        if count == 63 and scalar == b"int":
            decl = b"\x01type Box = rec data arr @" + key + b" byte\n"
            dep = group(member(b"probe.Box", decl, (key, digest(dep))))
            key = b"probe.Box"
            objects.extend((dep, decl))
            main = b"\x01fn main x @probe.Box = { }\n"
        else:
            main = b"\x01fn main x arr @" + key + b" byte = { }\n"
        root = group(member(b"probe.main", main, (key, digest(dep))))
        pack = lex.unit(root, main, *objects)
        test.exchange(peer, struct.pack("<I", 0xfffffffd) + digest(root) + pack, 0, reason)

        if count == 63 and scalar == b"int":
            # Queue defers Box, but the second type argument checks
            # it directly under main at the original depth.
            queue = b"\x01type Queue = wchan @probe.Box\n"
            queue_group = group(member(b"probe.Queue", queue, (key, digest(dep))))
            pair = b"\x01type Pair A B = rec a A, b B\n"
            pair_group = group(member(b"probe.Pair", pair))
            main = b"\x01fn main x @probe.Pair @probe.Queue @probe.Box = { }\n"
            root = group(member(b"probe.main", main, (key, digest(dep)), (b"probe.Pair", digest(pair_group)),
                                (b"probe.Queue", digest(queue_group))))
            pack = lex.unit(root, main, queue_group, queue, pair_group, pair, *objects)
            test.exchange(peer, struct.pack("<I", 0xfffffffd) + digest(root) + pack, 0, reason)

    # Arity is checked later. A short call must not let the next
    # demand read past the first call's bindings.
    decl = b"\x01fn f x T, y U = { }\n"
    dep = group(member(b"app.f", decl))
    main = b"\x01fn main = {\n  @app.f true\n  @app.f true 1\n}\n"
    root = group(member(b"app.main", main, (b"app.f", digest(dep))))
    pack = lex.unit(root, main, dep, decl)
    test.exchange(peer, struct.pack("<I", 0xfffffffd) + digest(root) + pack, 1 << 20)

    for op, name, target, reason in (
            (b"binary", b"child", b"fn child = { }", "binary needs a constant"),
            (b"prog", b"PIN", b"const PIN int = 1", "prog needs a function")):
        key = b"app." + name
        decl = b"\x01" + target + b"\n"
        dep = group(member(key, decl))
        main = b"\x01fn main = { let _ = " + op + b" @" + key + b" }\n"
        root = group(member(b"app.main", main, (key, digest(dep))))
        pack = lex.unit(root, main, dep, decl)
        test.exchange(peer, struct.pack("<I", 0xfffffffd) + digest(root) + pack, 0, reason)

    main = b"\x01fn main x = { }\n"
    root = group(member(b"main", main))
    test.exchange(peer, struct.pack("<I", 0xfffffffd) + digest(root) + lex.unit(root, main),
                  0, "at most one transferable argument")
    main = b"\x01fn main x @Choice = { }\n"
    tagged = b" | ".join(f"V{i}#{i}".encode() for i in range(256))
    for last in (b"0", b"256"):
        compare_order(b"type Choice = enum#u32 " + tagged + b" | Final#" + last, b"fn main x @Choice = { }")
    variants = b" | ".join(f"V{i}".encode() for i in range(257))
    text = b"\x01type Choice = enum " + variants + b"\n"
    choice = group(member(b"Choice", text))
    root = group(member(b"main", main, (b"Choice", digest(choice))))
    test.exchange(peer, struct.pack("<I", 0xfffffffd) + digest(root) + lex.unit(root, main, choice, text),
                  0, "more than 256 variants")

    a, b = b"\x01fn a = 1\n", b"\x01fn b = 2\n"
    first, second = group(member(b"a", a)), group(member(b"b", b))
    text = b"\x01fn main = @a + @b\n"
    wrong = group(member(b"main", text, (b"a", digest(second)), (b"b", digest(first))))
    reject("wrong source revision", wrong, text, first, second, a, b)
    missing = group(member(b"main", text, (b"absent", digest(first))))
    reject("missing source declaration", missing, text, first, a)
    other = b"\x01-- comment\nfn a = 1\n"
    extra = group(member(b"a", other))
    duplicate = group(member(b"main", text, (b"a", digest(first)), (b"b", digest(extra))))
    reject("duplicate source declaration", duplicate, text, first, extra, a, other)
    for word, reason in ((b"missing", "unresolved source name"),
                         (b"@missing", "unresolved absolute reference")):
        absent = b"\x01fn main = " + word + b"\n"
        reject(reason, group(member(b"main", absent)), absent)
    draft = b"\x01fn draft = { a = 1 }\n"
    target = group(member(b"draft", draft))
    live = b"\x01fn main = { @draft () }\n"
    entry = group(member(b"main", live, (b"draft", digest(target))))
    reject("unresolved source name", entry, live, target, draft)
    tick = b"\x01const tick int = 1\n"
    unit = group(member(b"tick", tick))
    main = b"\x01fn main = {\n  let _ = 1@tick\n  let _ = sourceof @draft\n}\n"
    for name in (b"tick", b"tick.foo"):
        draft = b"\x01fn draft = " + name + b"\n"
        target = group(member(b"draft", draft))
        entry = group(member(b"main", main, (b"draft", digest(target)), (b"tick", digest(unit))))
        reject("expected an absolute source reference", entry, main, unit, tick, target, draft)
    record = b"\x01type Job = rec x Missing\n"
    job = group(member(b"Job", record))
    main = b"\x01fn main x @Job = { }\n"
    entry = group(member(b"main", main, (b"Job", digest(job))))
    reject("unresolved source name", entry, main, job, record)
    x, y = b"\x01fn x = 1\n", b"\x01fn y = @load.x ()\n"
    xgroup = group(member(b"load.x", x))
    ygroup = group(member(b"load.y", y, (b"load.x", digest(xgroup))))
    relative = b"\x01fn main = { let _ = @load.y () + load.x () }\n"
    entry = group(member(b"app.main", relative, (b"load.y", digest(ygroup))))
    reject("expected an absolute source reference", entry, relative, ygroup, y, xgroup, x)
    params = b"\x01fn f " + b", ".join(f"a{i} int".encode() for i in range(8000)) + b" = 0\n"
    callee = group(member(b"f", params))
    args = b"\x01fn main = @f" + b" { }" * 8000 + b"\n"
    entry = group(member(b"main", args, (b"f", digest(callee))))
    reject("too many visible bindings", entry, args, callee, params)
    for last in (b"for _ in 0..1 { }", b"let _ = 0"):
        full = b"\x01fn main = {\n" + b"  let _ = 0\n" * 4095 + b"  " + last + b"\n}\n"
        entry = group(member(b"main", full))
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + lex.unit(entry, full),
                      0, "too many visible bindings")
    long_word = b"\x01fn main = channel " + b"x" * 585 + b"\n"
    reject("unresolved source name", group(member(b"main", long_word)), long_word)
    shadow = b"\x01fn nop = nop ()\n"
    reject("expected an absolute source reference", group(member(b"nop", shadow)), shadow)
    decl = b"\x01fn nop -> int\n"
    system = group(member(b"nop", decl))
    call = b"\x01fn main = @nop ()\n"
    reject("unresolved absolute reference", group(member(b"main", call, (b"nop", digest(system)))), call, system, decl)
    unknown = b"\x01fn bogus\n"
    reject("root function has no body", group(member(b"bogus", unknown)), unknown)
    for letters, reason in ((b"A A", "duplicate type parameter"),
                            (b"A B C D E F G H I", "more than 8 type parameters")):
        definition = b"\x01type Box " + letters + b" = rec v A\n"
        reject(reason, group(member(b"Box", definition)), definition)
    for name, source, reason in (
            (b"main", b"fn main = channel (@opt int)", "unresolved absolute reference"),
            (b"int", b"fn int = arr 1 int", "expected an absolute source reference"),
            (b"main", b"fn main m int = 1m", "expected an absolute unit name"),
            (b"byte", b"const byte int = 1byte", "expected an absolute unit name")):
        value = b"\x01" + source + b"\n"
        reject(reason, group(member(name, value)), value)
    record = b"\x01type R = rec x int\n"
    rec_group = group(member(b"R", record))
    consume = b"\x01fn consume r @R = 1\n"
    consumer = group(member(b"consume", consume, (b"R", digest(rec_group))))
    for braces in (b"{ }", b"{ x = 1 }"):
        source = b"\x01fn main = @consume " + braces + b"\n"
        entry = group(member(b"main", source, (b"consume", digest(consumer))))
        reject("expected an explicit construction type", entry, source, consumer, consume, rec_group, record)
    tick = b"\x01type Tick = int\n"
    group_tick = group(member(b"Tick", tick))
    beat = b"\x01type Beat = point @Tick\n"
    group_beat = group(member(b"Beat", beat, (b"Tick", digest(group_tick))))
    for expr, reason in ((b"x + x", "incompatible point operands"),
                         (b"1 - x", "incompatible point operands"),
                         (b"x == y", "incompatible point operands"),
                         (b"-x", "expected a numeric operand"),
                         (b"y * y", "cannot multiply two quantities"),
                         (b"2 / y", "cannot divide a scalar by a quantity")):
        text = b"\x01fn main x @Beat = {\n  let y = x - x\n  let _ = y\n  let _ = " + expr + b"\n}\n"
        entry = group(member(b"main", text, (b"Beat", digest(group_beat))))
        packet = lex.unit(entry, text, group_beat, beat, group_tick, tick)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, reason)
    for actual, target in ((b"Beat", b"Tick"), (b"Tick", b"Beat")):
        text = b"\x01fn main n @" + actual + b" = {\n  var dst = arr 2 @" + target + b"\n  dst[0] = n\n}\n"
        entry = group(member(b"main", text, (b"Beat", digest(group_beat)), (b"Tick", digest(group_tick))))
        packet = lex.unit(entry, text, group_beat, beat, group_tick, tick)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "incompatible assignment")
    position = b"\x01type Pos = int\n"
    group_pos = group(member(b"Pos", position))
    wrap = b"\x01fn wrap x T -> opt T = x\n"
    wrapper = group(member(b"wrap", wrap))
    text = (b"\x01fn main x @Pos = {\n  let pair, _ = { { 1, 2 }, 0 }\n"
            b"  let _ = if true then @wrap pair else { x, 2 }\n}\n")
    entry = group(member(b"main", text, (b"Pos", digest(group_pos)), (b"wrap", digest(wrapper))))
    packet = lex.unit(entry, text, group_pos, position, wrapper, wrap)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "incompatible branches")
    text = b"\x01fn main x @Pos = { let _, _ = if true then { { 1, 2 }, 0 } else { { x, 2 }, 0 } }\n"
    entry = group(member(b"main", text, (b"Pos", digest(group_pos))))
    packet = lex.unit(entry, text, group_pos, position)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "incompatible branches")
    text = b"\x01fn main n int = {\n  var dst = arr 2 @Pos\n  dst[0] = n\n}\n"
    entry = group(member(b"main", text, (b"Pos", digest(group_pos))))
    packet = lex.unit(entry, text, group_pos, position)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "incompatible assignment")
    state = b"\x01type State = enum A | B x int, y byte\n"
    owner = group(member(b"State", state))
    for arms, reason in (
            (b"@A => return", "incomplete enum match"),
            (b"@A | @A => return", "duplicate pattern"),
            (b"@B _ => return", "wrong number of pattern bindings"),
            (b"@B x => return", "wrong number of pattern bindings"),
            (b"@B _ unused => return", "unused binding"),
            (b"1 => return", "expected a variant of the matched enum"),
            (b"@A => return\n    @B _ _ => return\n    _ => return", "duplicate pattern")):
        if b"\n" in arms:
            text = b"\x01fn main x @State = {\n  match x {\n    " + arms + b"\n  }\n}\n"
        else:
            text = b"\x01fn main x @State = { match x { " + arms + b" } }\n"
        entry = group(member(b"main", text, (b"State", digest(owner))))
        packet = lex.unit(entry, text, owner, state)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, reason)
    other = b"\x01type State = enum A\n"
    foreign = group(member(b"other.State", other))
    text = b"\x01fn main x @State = { match x { @other.A => return } }\n"
    entry = group(member(b"main", text, (b"State", digest(owner)), (b"other.State", digest(foreign))))
    packet = lex.unit(entry, text, owner, state, foreign, other)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "expected a variant of the matched enum")
    for body, op in ((b"enum A | B", b"=="), (b"enum#byte A#0 x int | B#1", b"!="),
                     (b"enum#byte A#0 | B#1", b"<")):
        state = b"\x01type State = " + body + b"\n"
        owner = group(member(b"State", state))
        text = b"\x01fn main x @State = { let _ = x " + op + b" x }\n"
        entry = group(member(b"main", text, (b"State", digest(owner))))
        packet = lex.unit(entry, text, owner, state)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "expected numeric operands")
    text = b"\x01fn main x @Pos = {\n  let y = 1\n  let _ = x == y\n}\n"
    entry = group(member(b"main", text, (b"Pos", digest(group_pos))))
    packet = lex.unit(entry, text, group_pos, position)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "incompatible operands")
    for ty, body, reason in (
            (b"int align 8", b"let _ = @dst", "placed global requires raw code"),
            (b"str", b"@dst[0] = 1", "element is read-only"),
            (b"byte", b"@dst = 256", "integer literal out of range"),
            (b"cap prog0", b"let _ = @dst", "global has no zero value")):
        glob = b"\x01global dst " + ty + b"\n"
        data = group(member(b"dst", glob))
        source = b"\x01fn main = { " + body + b" }\n"
        entry = group(member(b"main", source, (b"dst", digest(data))))
        packet = lex.unit(entry, source, data, glob)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, reason)
    for fields, body, reason in (
            (b"n int", b"b.n = 1", "element is read-only"),
            (b"n byte", b"var dst = b; dst.n = 256", "integer literal out of range"),
            (b"old int deprecated", b"var x = b; let _ = ref x.old", "deprecated field"),
            (b"memory cap Memory, cells view byte in memory", b"var x = b; let _ = ref x.memory", "field only set at construction"),
            (b"old int deprecated", b"b.old = 1", "deprecated field"),
            (b"old arr 2 byte deprecated", b"b.old[0..1] = b.old[0..1]", "deprecated field"),
            (b"xs arr 2 byte", b"b.xs[0..1] = b.xs[0..1]", "expected an assignment target"),
            (b"old arr 2 byte deprecated", b"var x = b; x.old[0] = 1", "deprecated field"),
            (b"xs arr 2 byte", b"var x = b; x.xs.len = 1", "expected an assignment target"),
            (b"memory cap Memory, cells view byte in memory", b"b.cells = b.cells", "field only set at construction")):
        record = b"\x01type Bag = rec " + fields + b"\n"
        bag = group(member(b"Bag", record))
        if b"; " in body:
            body = b"{\n  " + body.replace(b"; ", b"\n  ") + b"\n}"
        else:
            body = b"{ " + body + b" }"
        source = b"\x01fn main b @Bag = " + body + b"\n"
        entry = group(member(b"main", source, (b"Bag", digest(bag))))
        packet = lex.unit(entry, source, bag, record)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, reason)
    # A range of a slice is a temporary. Its read-only element
    # has no binding to hold a tested handle.
    helper = b"\x01fn guard x slice opt cap Memory = { assert x[0..1][0] }\n"
    guard = group(member(b"guard", helper))
    source = b"\x01fn main x arr 1 opt cap Memory = @guard x\n"
    entry = group(member(b"main", source, (b"guard", digest(guard))))
    packet = lex.unit(entry, source, guard, helper)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "discarded temporary handle")
    full = (b"\x01fn main x opt int = {\n" + b"  let _ = 0\n" * 4094
            + b"  if if x then 1 else x then return\n}\n")
    entry = group(member(b"main", full))
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + lex.unit(entry, full),
                  0, "too many visible bindings")
    for branch in (b"  if let _ = y then 0 else x\n",
                   b"  match y {\n    Some _ => 0\n    None => x\n  }\n"):
        helper = (b"\x01fn guard x opt int, y opt int -> int = {\n" + b"  let _ = 0\n" * 4092
                  + b"  assert x\n" + branch + b"}\n")
        guard = group(member(b"guard", helper))
        source = b"\x01fn main x opt int = { let _ = @guard x x }\n"
        entry = group(member(b"main", source, (b"guard", digest(guard))))
        packet = lex.unit(entry, source, guard, helper)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "too many visible bindings")
    record = b"\x01type Bag = rec owner obj int, n int\n"
    bag = group(member(b"Bag", record))
    helper = b"\x01fn get -> ref @Bag = { loop { } }\n"
    callee = group(member(b"get", helper, (b"Bag", digest(bag))))
    source = b"\x01fn main = { let _ = copy @get () }\n"
    root = group(member(b"main", source, (b"get", digest(callee))))
    packet = lex.unit(root, source, bag, record, callee, helper)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, "cannot copy an owned object")
    compare_order(b"fn main x slice obj int = { let _ = (copy x).len }")
    for source, reason in (
            (b'fn main x i8 = { let _ = x == - -128 }', "integer literal out of range"),
            (b'fn main = { let _ = await 1 }', "await takes a task"),
            (b'fn main m cap Memory = { await m, m }', "await a lent binding on its own"),
            (b'fn main m cap Memory = { await clone m }', "await a lent binding on its own"),
            (b'fn main c cell = {\n  await ' + b'c, ' * 32 + b'c\n}', "await of more than 32 tasks"),
            (b'fn main c cell = {\n  await ' + b'c, ' * 32 + b'(!c)\n}', "expected a boolean operand"),
            (b'fn main x byte = { let _ = !x }', "expected a boolean operand"),
            (b'fn main x opt cap Memory = { if x then x }', "discarded result"),
            (b'fn main x opt cap Memory = { if if true then x else x then return }', "discarded temporary handle"),
            (b'fn main = {\n  let x = arr 1 slice opt cap Memory\n  assert x[0..1][0][0]\n}', "discarded temporary handle"),
            (b'fn main x byte = {\n  let _ = match x {\n    256 => 1\n    _ => 0\n  }\n}', "integer literal out of range"),
            (b'fn main x int = {\n  let _ = match x {\n    1 | 1 => 2\n    _ => 0\n  }\n}', "duplicate pattern"),
            (b'fn main x int = { let _ = match x { 1 => 2 } }', "integer match needs a default arm"),
            (b'fn main x int = {\n  match x {\n    1 => assert 42\n    1 => { }\n    _ => { }\n  }\n}', "expected a boolean condition"),
            (b'fn main x bool = { match x { _ => { } } }', "expected an integer, option or enum match"),
            (b'fn main x opt int = { match x { None => { } } }', "incomplete option match"),
            (b'fn main x opt int = { match x { Some => { } } }', "wrong number of pattern bindings"),
            (b'fn main x opt int = { match x { None _ => { } } }', "wrong number of pattern bindings"),
            (b'fn main x opt int = { match x { Some v => { } } }', "unused binding"),
            (b'fn main x opt int = {\n  match x {\n    Some v => true\n    None => { }\n  }\n}', "discarded result"),
            (b'fn main x opt int = { if let v = x then true }', "discarded result"),
            (b'fn main x opt int = { match x { None | 1 => { } } }', "expected Some or None"),
            (b'fn main x opt int = { match x { None | None => { } } }', "duplicate pattern"),
            (b'fn main x opt int = {\n  match x {\n    None => { }\n    None => { }\n  }\n}', "duplicate pattern"),
            (b'fn main x opt int = {\n  match x {\n    Some _ => { }\n    None => { }\n    _ => { }\n  }\n}', "duplicate pattern"),
            (b'fn main = { let _ = None }', "None needs an optional context"),
            (b'fn main = { let _ = Some 1 2 }', "Some takes one argument"),
            (b'fn main = { let _ = Some ({ }) }', "Some needs a value"),
            (b'fn main = { if let _ = true then { } }', "if let needs an option"),
            (b'fn main x opt int = { if let y = x then { } }', "unused binding"),
            (b'fn main x int = { let x, _ = 1 }', "wrong number of bindings"),
            (b'fn main = { let _, _ = 1 }', "wrong number of bindings"),
            (b'fn main = { let _ = { 1, 2 } }', "wrong number of bindings"),
            (b'fn main = { let _, _ = { 1, { } } }', "tuple element has no value"),
            (b'fn main = { 1, 2 }', "discarded values after a comma"),
            (b'fn main = { let _ = byte 256 }', "integer literal out of range"),
            (b'fn main = { let _ = int true }', "expected a number or matching enum tag"),
            (b'fn main = { let _ = try true }', "binding has no value"),
            (b'fn main = { try 1 }', "try needs a boolean or option"),
            (b'fn main = { let _ = try None }', "None needs an optional context"),
            (b'fn main x slice obj int = { let _ = (copy x)[0] }', "cannot copy an owned object"),
            (b'fn main x slice obj int = { let _ = (copy x)[0..1] }', "cannot copy an owned object"),
            (b'fn main x arr 1 obj int = { let _ = copy x[0] }', "cannot copy an owned object"),
            (b'fn main x slice obj int = { let _ = copy x }', "cannot copy an owned object"),
            (b'fn main x opt obj int = { let _ = try x }', "cannot copy an owned object"),
            (b'fn main = {\n  var x = 1\n  let _ = ref (0..x)\n}', "ref needs a place"),
            (b'fn main = {\n  var x = 1\n  ref x = ref x\n}', "expected an assignment target"),
            (b'fn main = {\n  var x = 1\n  let r = ref x\n  ref r = ref x\n}', "expected an assignment target"),
            (b'fn main = {\n  var x = 1\n  var y = 2\n  var r = ref x\n  ref r = ref y\n}', "expected an assignment target"),
            (b'fn main = { let _ = ref 1 }', "ref needs a place"),
            (b'fn main x int = { let _ = ref x }', "element is read-only"),
            (b'fn main x str = { let _ = ref x[0] }', "element is read-only"),
            (b'fn main x str = { let _ = ref x.len }', "ref needs a place"),
            (b'fn main x str = { let _ = ref x[0..1] }', "ref needs a place"),
            (b'fn main = { let _ = copy 1 }', "copy needs a reference, view or slice"),
            (b'fn main = { let _ = copy arr 2 byte }', "copy needs a reference, view or slice"),
            (b'fn main = { let _ = memsize 0 }', "incompatible argument"),
            (b'fn main = { let _ = randombytes "abc" }', "incompatible argument"),
            (b'fn main = { let _ = sha256 1 }', "incompatible argument"),
            (b'fn main tx wchan byte = { assert send tx 256 }', "integer literal out of range"),
            (b'fn main tx wchan int = { let _ = recv tx }', "incompatible argument"),
            (b'fn main = {\n  let xs = buffer int\n  push xs 1\n}', "buffer is not writable"),
            (b'fn main = {\n  let xs = buffer int\n  trim xs\n}', "buffer is not writable"),
            (b'fn main = {\n  var xs = arr 1 int\n  trim xs\n}', "expected a buffer"),
            (b'fn main = {\n  var xs = buffer byte\n  push xs 256\n}', "integer literal out of range"),
            (b'fn main = {\n  var xs = buffer int\n  push xs true\n}', "incompatible buffer element"),
            (b'fn main = {\n  var xs = buffer int\n  push xs\n}', "wrong number of arguments"),
            (b'fn main = {\n  var xs = buffer int\n  trim xs 1\n}', "wrong number of arguments"),
            (b'fn main src slice arr 2 byte = {\n  var xs = buffer view byte\n  push xs src[0]\n}', "cannot write through a slice"),
            (b'fn main src slice arr 2 byte = {\n  var xs = buffer view byte\n  push xs {\n'
             b'    let unused = 1\n    src[0]\n  }\n}', "cannot write through a slice"),
            (b'fn main = drop 1', "drop needs a handle"),
            (b'fn main m cap Memory = drop (clone m)', "drop needs a local owner"),
            (b'fn main m opt cap Memory = { if m then { let _ = lend m } }', "lend needs a Memory or Display binding"),
            (b'fn main m cap Memory = { let _ = clone m m }', "expected one handle argument"),
            (b'fn main d cap Display = { let _ = clone d }', "clone needs a channel or Memory"),
            (b'fn main tx wchan int = { let _ = lend tx }', "lend needs a Memory or Display binding"),
            (b'fn main m cap Memory = { let _ = lend (clone m) }', "lend needs a Memory or Display binding"),
            (b'fn main = { let _ = load bool "x" 0 }', "load takes a number type"),
            (b'fn main = { let _ = recordmount 0 }', "incompatible argument"),
            (b'fn main = { let _ = recordeditread 1 2 "x" }', "incompatible argument"),
            (b'fn main = { let _ = recordhashstep 1 "x" 2 3 }', "wrong number of arguments"),
            (b'fn main rx rchan int = { let _ = sendraw rx "x" rx }', "expected a Memory or sending handle gift"),
            (b'fn main = select { }', "select has no cases"),
            (b'fn main = select { recv 1 _ => { } }', "wrong select operand"),
            (b'fn main = select { until true => { } }', "expected a clock reading"),
            (b'fn main = select {\n  until 0 => { }\n  until 1 => { }\n}', "select has more than one until case"),
            (b'fn main tx wchan byte = select { send tx true _ => { } }', "incompatible send value"),
            (b'fn main rx rchan int = select { recv rx x => true }', "discarded result"),
            (b'fn main rx rchan int = select { recv rx x => { } }', "unused binding"),
            (b'fn main = { let _ = load u32 1 }', "wrong number of arguments"),
            (b'fn main = { let _ = load u32 "x" }', "wrong number of arguments"),
            (b'fn main = { let _ = decode int 1 }', "incompatible argument"),
            (b'fn main m cap Memory = { let _ = map (arr 4 byte) m }', "expected a type"),
            (b'fn main = { let _ = map u32 0 }', "incompatible argument"),
            (b'fn main = { let _, _ = channel int (1 + 1) }', "channel capacity needs a literal or constant"),
            (b'fn main = { let _, _ = channel int 0 }', "expected a positive count"),
            (b'fn main = { let _, _ = channel int 65536 }', "channel capacity exceeds 65535"),
            (b'fn main = { let _ = encode (yield ()) }', "incompatible argument"),
            (b'fn main = { let _ = encode (loop { }) }', "unbound type variable"),
            (b'fn main = { let _ = int 1 2 }', "conversion takes one argument"),
            (b'fn main = {\n  var n = 0\n  n = 1.25\n  let _ = n\n}', "decimal needs a floating point type"),
            (b'fn main x byte = { assert x }', "expected a boolean condition"),
            (b'fn main x int = { panic x }', "expected a panic message"),
            (b'fn main x opt int = {\n  if true then { } else assert x\n  let _ = x + 1\n}', "incompatible operands"),
            (b'fn main x opt int = {\n  if true then assert x\n  let _ = x + 1\n}', "incompatible operands"),
            (b'fn main x opt int = {\n  var y = x\n  assert y\n  let _ = y + 1\n}', "incompatible operands"),
            (b'fn main x opt cap Memory = { assert if true then x else x }', "discarded temporary handle"),
            (b'fn main x byte = { if x then return }', "expected a boolean condition"),
            (b'fn main x byte = { let _ = x == true }', "incompatible operands"),
            (b'fn main x byte = { let _ = x && x }', "expected boolean operands"),
            (b'fn main x bool = { return if x then { } else if x then 1 else 2 }', "incompatible branches"),
            (b'fn main x bool = { return if x then 1 else 2 }', "wrong return type"),
            (b'fn main x bool = { let _ = if x then 1 else false }', "incompatible branches"),
            (b'fn main x byte = { if x == 0 then return 1 }', "wrong return type"),
            (b'fn main x opt wchan int = {\n  var dst = arr 1 opt cap Channel\n  dst[0] = x\n}', "incompatible assignment"),
            (b'fn main x opt rchan int = {\n  var dst = arr 1 opt cap Any\n  dst[0] = x\n}', "incompatible assignment"),
            (b'fn main x opt opt cap Memory = {\n  var dst = arr 1 opt opt cap Any\n  dst[0] = x\n}', "incompatible assignment"),
            (b'fn main x int = { let _ = x << 1 }', "expected unsigned operands"),
            (b'fn main x u32 = {\n  let a = arr 1 byte\n  let _ = x & a[0]\n}', "incompatible operands"),
            (b'fn main x bool = { let _ = -x }', "expected a numeric operand"),
            (b'fn main x bool = { let _ = x + x }', "expected numeric operands"),
            (b'fn main = { break }', "break outside a loop"),
            (b'fn main = {\n  loop { break }\n  continue\n}', "continue outside a loop"),
            (b'fn main x opt bool = { while x { } }', "expected a boolean condition"),
            (b'fn main = { loop { true } }', "discarded result"),
            (b'fn main x str = { for var c in x { let _ = c } }', "for var needs a receive channel"),
            (b'fn main x int = { for _ in x { } }', "expected a range, collection or receive channel"),
            (b'fn main x str = { for c in x { c = 1 } }', "immutable binding"),
            (b'fn main rx rchan int = { for i in rx { i = 1 } }', "immutable binding"),
            (b'fn main = { for i in 0..2 { } }', "unused loop variable"),
            (b'fn main i int = { for i in 0..2 { let _ = i } }', "name already bound"),
            (b'fn main = {\n  let r = 0..2\n  for i in r { let _ = i }\n}', "a range is not a value"),
            (b'fn main = { write 1 }', "incompatible argument"),
            (b'fn main = { exit true }', "incompatible argument"),
            (b'fn main = { nop 1 }', "wrong number of arguments"),
            (b'fn main = { write () }', "wrong number of arguments"),
            (b'fn main = { let _ = exit 1 }', "binding has no value"),
            (b'fn main x int = { x = 1 }', "immutable binding"),
            (b'fn main = {\n  let x = 1\n  x = 2\n}', "immutable binding"),
            (b'fn main = {\n  var x = 1\n  x = 2\n}', "unused binding"),
            (b'fn main = { bedrock (1 + true) }', "incompatible operands"),
            (b'fn main = { bedrock (binary "x") }', "binary needs a named string constant"),
            (b'fn main = { bedrock (1 + 2) }', "invalid bedrock digest"),
            (b'fn main = bedrock (1 + true)', "bedrock takes one digest"),
            (b'fn main = { bedrock "' + b"0" * 64 + b'" }', "invalid bedrock digest"),
            (b'fn main = { bedrock "' + b"F" * 64 + b'" }', "invalid bedrock digest"),
            (b'fn main = {\n  let _ = 1\n  bedrock "x"\n}', "bedrock takes one digest"),
            (b'fn main = bedrock "x"', "bedrock takes one digest"),
            (b'fn main = { bedrock "x" "y" }', "bedrock takes one digest"),
            (b'fn main x str = { x[0] = 1 }', "element is read-only"),
            (b'fn main x arr 2 int = { x[0] = 1 }', "element is read-only"),
            (b'fn main x arr 2 byte = {\n  var y = x\n  y[0] = true\n}', "incompatible assignment"),
            (b'fn main x byte = { for i in 0..x { let _ = i } }', "range needs int endpoints")):
        compare_site(source, reason=reason)
    for signature, call, reason in (
            (b"x T, y T", b"1 x", "incompatible argument"),
            (b"x T, y T", b"true x", "incompatible argument"),
            (b"x T", b"x x", "wrong number of arguments")):
        compare_site(b"fn main x u32 = @take " + call, b"fn take " + signature + b" = { }\n", reason)
    for signature, main, reason in (
            (b"x T, y T = { }", b" x byte = @take x 256", "integer literal out of range"),
            (b"x T = { }", b" = { x => @take 1 }", "parameterized block outside call"),
            (b"x T = { }", b" = @take { 1 }", "expected a value argument"),
            (b"f (fn -> int) = { let _ = f () }", b" = @take 1", "expected a block argument"),
            (b"f (fn -> int) = { let _ = f () }", b" = @take { true }", "wrong block result"),
            (b"f (fn) = { let _ = f }", b" = @take { }", "a function is not a value"),
            (b"f (fn -> view T) = { }", b" a slice arr 2 int = @take { a[0] }", "cannot write through a slice"),
            (b"x T, f (fn -> T) = { }", b" = @take (Some true) { return true }", "wrong return type"),
            (b"f (fn -> ref T) = { }", b" = {\n  var x = 1\n  @take { return x }\n}", "wrong return type"),
            (b"f (fn int) = f 1", b" = @take { a b => }", "wrong number of block parameters"),
            (b"f (fn int) = f 1", b" = @take { a => }", "unused binding"),
            (b"f (fn int) = f 1", b" = @take { a => true }", "discarded result"),
            (b"f (fn int) = f 1", b" it int = @take { }", "name already bound"),
            (b"f (fn T -> T) -> T = loop { }", b" = print (@take { it })", "unknown block parameter type"),
            (b"f (fn T) = { }", b" = @take { }", "unknown block parameter type"),
            (b"f (fn) = f ()", b" = @take { return from take }", "not the enclosing function"),
            (b"f (fn) = f ()", b" = @take { return true from main }", "wrong return type"),
            (b"f (fn) = f 1", b" = @take { }", "wrong number of arguments"),
            (b"f (fn) = f ()", b" = @take { true }", "discarded result"),
            (b"f (fn) = f ()", b" = loop { @take { break } }", "break outside a loop"),
            (b"x T = { }", b" = (@take 1) true", "expected a direct function call"),
            (b"x T -> T = x", b" = {\n  @take true\n  let _ = @take 1\n}", "discarded result"),
            (b"x opt T = { }", b' = @take (Some (loop { }))', "unbound type variable"),
            (b"x opt opt int = { }", b' = @take (Some (Some (loop { })))', "incompatible argument"),
            (b"-> int, bool = 1, true", b" = @take ()", "discarded result"),
            (b"-> int, byte = 1, 256", b" = @take ()", "integer literal out of range"),
            (b"x T -> T = x", b" = @take true", "discarded result"),
            (b"= { }", b" = {\n  let x = @take ()\n  let _ = x\n}", "binding has no value"),
            (b"x view int = { }", b" a slice arr 2 int = @take a[0]", "cannot write through a slice"),
            (b"x view T = { }", b" a slice arr 2 int = @take a[0]", "cannot write through a slice"),
            (b"x view int = { }", b" a slice arr 2 int = {\n  let b = arr 2 int\n  @take (if true then a[0] else b)\n}", "cannot write through a slice"),
            (b"x view int = { }", b" a slice arr 2 int = {\n  let b = arr 2 int\n  @take (if true then b else a[0])\n}", "cannot write through a slice"),
            (b"x ref bool = { }", b" = {\n  var x = true\n  @take (if true then x else x)\n}", "incompatible argument"),
            (b"x ref bool = { }", b" = {\n  var x = true\n  @take (!x)\n}", "incompatible argument"),
            (b"x ref bool = { }", b" = {\n  var x = true\n  @take (true == x)\n}", "incompatible argument"),
            (b"x ref bool = { }", b" = {\n  var x = true\n  @take (true && x)\n}", "incompatible argument"),
            (b"x ref int = { x = x }", b" = {\n  var n = 0\n  @take n\n}", "immutable binding"),
            (b"x ref int = { x = true }", b" = {\n  var n = 0\n  @take n\n}", "incompatible assignment"),
            (b"x opt opt ref int = {\n  assert x\n  assert x\n  x = x\n}", b" = {\n  var n = 0\n  @take n\n}", "immutable binding"),
            (b"x opt ref int = { x = 1 }", b" = {\n  var n = 0\n  @take n\n}", "incompatible assignment"),
            (b"x view byte = { x = 1 }", b" = {\n  var n = arr 1 byte\n  @take n\n}", "incompatible assignment"),
            (b"x ref T = { }", b" = @take 1", "incompatible argument"),
            (b"x ref int = { }", b" x int = @take x", "immutable binding"),
            (b"x opt ref T = { }", b" x int = @take x", "immutable binding"),
            (b"x opt opt ref T = { }", b" x int = @take x", "immutable binding"),
            (b"x prog T = { }", b" x prog0 = @take x", "incompatible argument"),
            (b"x cap prog T = { }", b" x cap prog0 = @take x", "incompatible argument")):
        compare_site(b"fn main" + main, b"fn take " + signature + b"\n", reason)
    compare_site(b"fn main = { let _ = @take () }",
                 b"fn take -> ref int = {\n  var n = 1\n  let p = Some (Some (ref n))\n  assert p\n  assert p\n  p\n}\n")
    compare_site(b"fn main = { let _ = @take () }",
                 b"fn take -> opt opt ref int = {\n  var n = 1\n  @relay n\n}\n",
                 dependency=b"fn relay x opt opt ref int -> opt opt ref int = x\n")
    compare_site(b"fn main = { let _ = @take () }",
                 b"fn take -> view int = {\n  var a = arr 3 int\n  let v = @relay a\n  v[1..2]\n}\n",
                 dependency=b"fn relay x view T -> view T = x\n")
    compare_site(b"fn main = { let _ = @take () }",
                 b'fn take -> str = {\n  var a = arr 2 byte\n  return @choose "ok" a\n}\n',
                 dependency=b"fn choose p str, q str -> str = if true then p else q\n")
    compare_site(b"fn main = { let _ = @take () }",
                 b"fn take -> ref int = {\n  var a = buffer int\n  @relay a\n}\n",
                 dependency=b"fn relay x ref buffer int -> ref int = push x 1\n")
    compare_site(b"fn main = { let _ = @take () }",
                 b"fn take -> slice int = {\n  var a = arr 2 int\n  @relay a\n}\n",
                 dependency=b"fn relay x ref arr 2 int -> slice int = copy x\n")
    compare_site(b"fn main = { let _ = @take () }",
                 b"fn take -> view int = {\n  var a = arr 2 int\n  if true then return @relay a\n  a\n}\n",
                 dependency=b"fn relay x view int -> view int = x\n")
    compare_site(b"fn main = {\n  var a = buffer 8 int\n  if let r = Some (push a 1) then {\n"
                 b"    trim a\n    let _ = r\n  }\n}")
    compare_site(b"fn main = {\n  var a = buffer 8 int\n  push a 1\n  match Some (ref a[0]) {\n"
                 b"    Some r => {\n      trim a\n      let _ = r\n    }\n    None => { }\n  }\n}")
    compare_site(b"fn main = {\n  var a = buffer str\n  for x in a {\n    trim a\n    let _ = x\n  }\n}")
    compare_site(b"fn main = {\n  var a = buffer 4 int\n  var b = buffer 4 int\n"
                 b"  let v, _ = { push a 1, push b 1 }\n  trim a\n  let _ = v\n}")
    compare_site(b"fn main = @take { a b =>\n  var c = buffer int\n  let v = if true then a else b\n"
                 b"  trim c\n  let _ = v\n}", b"fn take f (fn view int, view int) = { }\n")
    compare_site(b"fn main = {\n  var b = arr 1 int\n  var a = buffer opt view int\n  push a (Some b[0..1])\n"
                 b"  if let r = a[0] then {\n    trim a\n    let _ = r\n  }\n}")
    # Reserve the destination before a nested initializer. Graph
    # overflow belongs to the deepest callee at statement zero.
    stacks = b"  let _ = buffer int\n"
    compare_site(b"fn main = {\n" + stacks * 64 + b"  if true then let _ = buffer int\n}")
    compare_site(b"fn main x opt buffer int = {\n" + stacks * 63 + b"  if let _ = x then { }\n}")
    compare_site(b"fn main x buffer int = {\n  let _, _ = { { x, x }, 0 }\n" + stacks * 62 + b"}")
    compare_site(b"fn main x buffer int = {\n" + stacks * 62 +
                 b"  let _, _ = {\n    let _ = buffer int\n    { x, 1 }, 0\n  }\n" + stacks + b"}")
    compare_site(b"fn main = {\n  let _ = @text\n" + stacks * 64 + b"}", b"persist text str\n")
    compare_site(b"fn main x buffer int = {\n  let _ = x.len\n  let _ = @y\n}",
                 b"global y int = @deep ()\n", dependency=b"fn deep -> int = {\n" + stacks * 64 + b"  1\n}\n")
    compare_site(b"fn main = {\n" + stacks * 65 + b"}")
    # The two arms yield different slots. Either may be read
    # after the last operand allocates its own buffer.
    place = b"    var a = buffer int\n    push a 42\n    a[0]\n"
    compare_site(b"fn main = {\n" + stacks * 62 + b"  assert (if true then {\n" + place +
                 b"  } else {\n    let _ = buffer int\n" + place + b"  }) + {\n" + place + b"  } == 42\n}")
    compare_site(b"fn main = {\n" + stacks * 62 + b"  let _ = {\n    var a = buffer int\n"
                 b"    var b = buffer int\n    (if true then a else b).len\n  } + {\n" + place + b"  }\n}")
    compare_site(b"fn main = {\n" + stacks * 63 + b"  let _ = {\n    var a = buffer int\n"
                 b"    push a 42\n    (@relay a)[0]\n  } + {\n" + place + b"  }\n}",
                 b"fn relay a view int -> view int = a\n")
    compare_site(b"fn main = {\n" + stacks * 62 + b"  let _ = {\n    let a = @R { }\n"
                 b"    let b = @R { }\n    (if true then a else b).n\n  } + {\n" + place + b"  }\n}",
                 b"type R = rec n int, a buffer int\n")
    # A variable-size projection needs an extra stack unless
    # the base is a place or the binding supplies the destination.
    row = b"type R = rec n int, a buffer int\n"
    compare_site(b"fn main = {\n" + stacks * 63 + b"  let a = @R { }\n  let _ = a.a.len\n"
                 b"  let _ = { a }.a.len\n" + stacks + b"}", row)
    compare_site(b"fn main = {\n" + stacks * 62 + b"  let a = @R { }\n  let _ = { a }.a\n" + stacks + b"}", row)
    compare_site(b"fn main = {\n" + stacks * 61 + b"  let _ = {\n    let a = @R { }\n"
                 b"    let b = @R { }\n    (if true then a else b).a.len\n  } + {\n" + place + b"  }\n}", row)
    compare_site(b"fn main x opt opt cap Memory = { assert try x }")
    compare_site(b"fn main x opt @R = { assert (try x).a }", b"type R = rec a opt cap Memory\n")
    compare_site(b"fn main x @Outer = {\n" + stacks * 62 + b"  let _ = try { x }.a\n}",
                 b"type Outer = rec a opt @Inner\n", dependency=b"type Inner = rec s str\n")
    compare_site(b"fn main x @Outer = {\n" + stacks * 62 + b"  let _ = try x.a\n" + stacks + b"}",
                 b"type Outer = rec a opt @Inner\n", dependency=b"type Inner = rec s str\n")
    compare_site(b"fn main x opt @R = {\n" + stacks * 63 + b"  let _ = (try x).a.len\n" + stacks + b"}", row)
    compare_site(b"fn main x opt @R = {\n" + stacks * 63 + b"  let _ = (try { x }).a.len\n" + stacks + b"}", row)
    compare_site(b"fn main = {\n" + stacks * 63 + b"  let a = buffer arr 1 str\n"
                 b"  let _ = a[0].len\n  let _ = { a }[0].len\n" + stacks + b"}")
    # The scalar copy keeps one place. The third later buffer
    # should fail, not the sibling operand.
    compare_site(b"fn main = {\n" + stacks * 62 + b"  let _ = {\n    var a = buffer int\n"
                 b"    push a 1\n    var b = buffer int\n    push b 2\n"
                 b"    copy (if true then ref a[0] else ref b[0])\n  } + {\n" + place + b"  }\n" + stacks * 3 + b"}")
    sibling = b" + {\n    let c = buffer int\n    c.len\n  }\n" + stacks * 4 + b"}"
    for then_ref, else_ref in [(b"ref a[0]", b"ref b[0]"), (b"ref b[0]", b"ref a[0]")]:
        compare_site(b"fn main = {\n" + stacks * 62 + b"  var a = buffer int\n  push a 0\n"
                     b"  let _ = {\n    var b = buffer int\n    push b 1\n    copy (if true then " + then_ref +
                     b" else " + else_ref + b")\n  }" + sibling)
    compare_site(b"fn main = {\n" + stacks * 63 + b"  let _ = {\n    var a = buffer int\n"
                 b"    push a 0\n    var b = 0\n    copy (if true then ref a[0] else ref b)\n  }" + sibling)
    compare_site(b"fn main = {\n" + stacks * 62 + b"  let _ = {\n    let a = @R { }\n"
                 b"    let b = @R { }\n    if true then a else b\n  }.n" + sibling,
                 b"type R = rec n int, a buffer int\n")
    compare_site(b"fn main = {\n" + stacks * 61 + b"  let _ = {\n    let _ = buffer int\n"
                 b"    (if true then {\n      let a = buffer int\n      a\n    } else {\n"
                 b"      let _ = buffer int\n      let b = buffer int\n      b\n    }).len\n  }" + sibling)
    compare_site(b"fn main x opt buffer int = {\n" + stacks * 62 +
                 b"  let _ = (if let y = x then y.len else 0) + {\n" + place + b"  }\n}")
    compare_site(b"fn main x buffer int = {\n" + stacks * 62 +
                 b"  let _ = {\n    let y = Some x\n    (try y).len\n  } + {\n" + place + b"  }\n}")
    compare_site(b"fn main x opt buffer int = {\n" + stacks * 61 +
                 b"  let _ = match x {\n    None => {\n      let a = buffer int\n      a.len\n    }\n"
                 b"    Some _ => {\n      let b = buffer int\n      b.len\n    }\n  } + {\n" + place + b"  }\n}")
    compare_site(b"fn main x buffer int = {\n" + stacks * 61 +
                 b"  let _ = (if true then {\n    let _, y = { { x, 1 }, x }\n    y.len\n"
                 b"  } else {\n    let _ = buffer int\n" + place + b"  }) + {\n" + place + b"  }\n}")
    compare_site(b"fn main = {\n" + stacks * 63 +
                 b"  let _ = {\n    let _ = buffer int\n    buffer int\n  }\n}")
    compare_site(b"fn main = {\n" + stacks * 60 + b"  @deep ()\n}",
                 b"fn deep = {\n" + stacks * 5 + b"}\n")
    compare_site(b"fn main = {\n  var a = buffer byte\n  var b = buffer byte\n  var c = buffer byte\n"
                 b"  print (if true then a[0..0] else @hold b) {\n    trim c\n    1\n  }\n}",
                 b"fn hold a ref buffer byte -> view byte = a[0..0]\n")
    compare_site(b"fn main = {\n  var a = buffer arr 1 byte\n  push a (arr 1 byte)\n"
                 b"  print a[0] {\n    trim a\n    1\n  }\n}")
    compare_site(b"fn main = {\n  print {\n    var a = buffer 1 byte\n    ref a\n  } {\n"
                 b"    var b = buffer byte\n    trim b\n    1\n  }\n}")
    compare_site(b"fn main = {\n  var a = buffer byte\n  print a {\n    trim a\n    1\n  }\n}")
    compare_site(b"fn main = {\n  var a = buffer 2 byte\n  print a[0..0] {\n    trim a\n    1\n  }\n}")
    compare_site(b"fn main = {\n  var a = buffer int\n  let v = a[0..0]\n  @relay a\n  let _ = v\n}",
                 b"fn relay p ref buffer int = @clear p\n", dependency=b"fn clear x ref buffer int = { trim x }\n")
    compare_site(b"fn main = {\n  var a = buffer int\n  let v = a[0..0]\n  @clear (ref ref a)\n  let _ = v\n}",
                 b"fn clear x ref buffer int = { trim (ref ref x) }\n")
    compare_site(b"fn main = {\n  var a = buffer int\n  for x in a[0..0] {\n    @clear a\n    let _ = x\n  }\n}",
                 b"fn clear x ref buffer int = { trim x }\n")
    compare_site(b"fn main = {\n  var a = buffer int\n  let v = a[0..0]\n  let p = ref a\n  @clear (ref p)\n  let _ = v\n}",
                 b"fn clear x ref buffer int = { trim x }\n")
    compare_site(b"fn main = {\n  var a = buffer 4 int\n  for x in ref a {\n    @clear a\n    let _ = x\n  }\n}",
                 b"fn clear x ref buffer 4 int = { trim x }\n")
    compare_site(b"fn main = {\n  var a = buffer 4 int\n  @clear a[0..0] a\n}",
                 b"fn clear v view int, x ref buffer 4 int = {\n  trim x\n  let _ = v\n}\n")
    compare_site(b"fn main = {\n  var a = buffer int\n  @reset a\n}",
                 b"fn reset x ref buffer int = {\n  let v = x[0..0]\n  x = buffer int\n  let _ = v\n}\n")
    compare_site(b"fn main = {\n  var b = arr 1 int\n  var a = buffer @Row\n  push a @Full { b[0..1] }\n"
                 b"  match a[0] {\n    @Full r => {\n      trim a\n      let _ = r\n    }\n    @Empty => { }\n  }\n}",
                 b"type Row = enum Full v view int | Empty\n")
    compare_site(b"fn main = {\n  var a = buffer int\n  push a 1\n  match (@Full { ref a[0] }) {\n"
                 b"    @Full r => {\n      trim a\n      let _ = r\n    }\n    @Empty => { }\n  }\n}",
                 b"type Row = enum Full v ref int | Empty\n")
    # A shrink summary follows the first field through record and
    # buffer parameters. Neither call may invalidate the live view.
    pair = b"type Pair = rec a buffer 8 int, b buffer 8 int"
    live = b"fn main = {\n  var r = @Pair { }\n  let v = r.a[0..0]\n  "
    compare_order(pair, b"fn reset p ref @Pair = { trim p.a }", b"fn relay p ref @Pair = @reset p",
                  live + b"@relay r\n  assert v.len == 0\n}")
    compare_order(pair, b"fn clear x ref buffer 8 int = { trim x }",
                  live + b"@clear r.a\n  assert v.len == 0\n}")
    tail = b"type Stage = rec bytes buffer byte"
    compare_order(tail, b"fn clear s ref @Stage = {\n  let v = s.bytes[0..1]\n  trim s.bytes\n  assert v[0] == 1\n}",
                  b"fn main = {\n  var s = @Stage { }\n  push s.bytes 1\n  @clear s\n}")
    compare_order(tail, b"fn clear s ref @Stage = { trim s.bytes }",
                  b"fn main = {\n  var s = @Stage { }\n  push s.bytes 1\n  let v = s.bytes[0..1]\n"
                  b"  @clear s\n  assert v[0] == 1\n}")
    chunk = b"type Chunk = rec data buffer 8 int"
    store = b"global chunks arr 2 @Chunk"
    page = b"fn page i int -> ref @Chunk = ref @chunks[i]"
    compare_order(chunk, store, page,
                  b"fn main = {\n  let p = @page 0\n  let v = p.data[0..0]\n  trim p.data\n  assert v.len == 0\n}")
    compare_order(chunk, store,
                  b"fn main = {\n  let v = @chunks[0].data[0..0]\n  trim @chunks[0].data\n  assert v.len == 0\n}")
    compare_order(chunk, b"type Outer = rec inner @Chunk",
                  b"fn main = {\n  var a = @Outer { }\n  let v = a.inner.data[0..0]\n  trim a.inner.data\n  assert v.len == 0\n}")
    compare_order(b"global bins arr 2 buffer 4 int",
                  b"fn main = {\n  let p = ref @bins[0]\n  let v = p[0..0]\n  trim p\n  assert v.len == 0\n}")
    # Placement checks the selected loan after the callee's result
    # is known. A joined view can protect either earlier local.
    compare_site(b"fn main = {\n  var a = buffer int\n  let v = @keep a[0..0]\n  trim a\n  assert v.len == 0\n}",
                 b"fn keep v view int -> view int = v\n")
    compare_site(b"fn main = {\n  var a = buffer 4 byte\n  var b = buffer 4 byte\n  var c = buffer 4 byte\n"
                 b"  let v = if true then a[0..0] else b[0..0]\n  trim c\n  assert v.len == 0\n}")
    compare_site(b'fn main = {\n  var a = copy "abc"\n  let _ = a[0..1]\n  a = copy ""\n}')
    compare_site(b"fn main = {\n  var a = arr 2 int\n  let _ = @take a\n}",
                 b"fn take p view int -> view int = {\n  var c = arr 2 int\n  @relay p p c\n}\n",
                 dependency=b"fn relay a view int, b view int, c view int -> view int = if true then a else b\n")
    compare_order(b"fn relay s str -> str = s",
                  b"fn make -> str = {\n  var a = buffer 1 byte\n  push a 42\n  @relay a\n}",
                  b"fn main = {\n  let s = @make ()\n  assert s[0] == 42\n}")
    compare_order(b"fn relay s str -> str = s",
                  b"global g int = {\n  let v = @relay (buffer 1 byte)\n  v.len\n}",
                  b"fn main = { assert @g == 0 }")
    compare_order(b"fn relay s str -> str = s",
                  b"global g int = {\n  var a = arr 1 byte\n  var b = arr 1 byte\n"
                  b"  var v = @relay a\n  v = @relay b\n  v.len\n}",
                  b"fn main = { assert @g == 1 }")
    compare_order(b"global g buffer 4 int",
                  b"fn main = {\n  let v = @g[0..0]\n  trim @g\n  assert v.len == 0\n}")
    compare_order(b"global g buffer 4 int", b"fn clear b ref buffer 4 int = { trim b }",
                  b"fn main = {\n  let v = @g[0..0]\n  @clear @g\n  assert v.len == 0\n}")
    compare_order(b"global g buffer int", b"fn relay -> view int = @g[0..0]",
                  b"global gv view int = @relay ()", b"fn main = { let _ = @gv }")
    compare_order(b"global g buffer int", b"type H = rec r view int",
                  b"fn main = { let _ = @H { @g[0..0] } }")
    compare_order(b"global g cap Memory = try memcreate 4096",
                  b"fn main = {\n  var m = try memcreate 4096\n  let _ = if true then @g else m\n}")
    compare_order(b"global g opt cap Memory",
                  b"fn main = {\n  match @g {\n    Some m => drop m\n    None => { }\n  }\n}")
    compare_order(b"global g opt cap Memory",
                  b"fn main x int = {\n  let _ = match @g {\n    Some _ => 0\n    None => x\n  }\n}")
    compare_order(b"global g opt opt cap Memory",
                  b"fn main = {\n  match try @g {\n    Some m => drop m\n    None => { }\n  }\n}")
    compare_order(b"type H = rec n int, p opt link int",
                  b"fn main = {\n  var a = @H { 1, None }\n  var b = @H { 2, None }\n"
                  b"  let d = if true then ref a else ref b\n  d.p = ref a.n\n}")
    compare_order(b"type H = rec n int, p opt link int", b"type T = rec v ref @H",
                  b"fn main = {\n  var a = @H { 1, None }\n  var t = @T { ref a }\n  t.v.p = ref a.n\n}")
    compare_order(b"type H = rec n int, p opt link int", b"fn visit x ref @H, f (fn ref @H) = f x",
                  b"fn main = {\n  var a = @H { 1, None }\n  var b = @H { 2, None }\n  @visit a { it.p = ref b.n }\n}")
    compare_order(b"type H = rec n int, p opt link int", b"type T = rec n int, v ref @H",
                  b"fn get t ref @T -> ref @H = t.v",
                  b"fn main = {\n  var a = @H { 1, None }\n  var t = @T { 2, ref a }\n"
                  b"  let b = @get t\n  b.p = ref t.n\n}")
    compare_order(b"type H = rec n int, p opt link int", b"global g buffer @H", b"global other buffer @H",
                  b"fn main = {\n  let h = push @g @H { 1, None }\n  push @other @H { 2, None }\n"
                  b"  h.p = ref @other[0].n\n}")
    compare_order(b"global g opt cap Space", b"fn main = { let _ = recordmount (try @g) }")
    compare_order(b"type A = " + b"opt " * 32 + b"cap Memory", b"type B = " + b"opt " * 33 + b"@A",
                  b"global g @B", b"fn main x @A = {\n  let _ = x\n  let _ = @g\n}")
    compare_order(b"global g opt cap Memory", b"fn main = { if let m = @g then drop m }")
    compare_order(b"global g cap Memory = try memcreate 4096",
                  b"fn take m cap Memory = drop m", b"fn main = @take @g")
    compare_order(b"type M = rec mem cap Memory, bytes view byte in mem",
                  b"fn main = {\n  let other = try memcreate 64\n  let mem = try memcreate 64\n"
                  b"  let _ = @M { mem, try map other }\n}")
    compare_order(b"type M = rec mem cap Memory, bytes view byte in mem",
                  b"fn build m cap Memory, f (fn view byte -> view byte) -> @M = @M { m, f (try map m) }",
                  b"fn main = {\n  let other = try memcreate 64\n"
                  b"  let _ = @build (try memcreate 64) { try map other }\n}")
    compare_order(b"fn apply f (fn view byte -> view byte) -> view byte = {\n  var a = arr 4 byte\n  f a\n}",
                  b"fn main = { let _ = @apply { it } }")
    compare_order(b"type M = rec mem cap Memory, bytes view byte in mem", b"global g buffer byte",
                  b"fn main = {\n  let mem = try memcreate 64\n  let _ = @M { mem, @g[0..0] }\n}")
    compare_order(b"type H = rec r opt view int", b"global g buffer @H",
                  b"global h buffer @H = @g", b"fn main = { let _ = @h }")
    compare_order(b"global g buffer int", b"type H = rec r view int",
                  b"fn build x view int -> @H = @H { x }",
                  b"fn main = { let _ = @build @g[0..0] }")
    compare_order(b"global g buffer int", b"type H = rec r view int",
                  b"fn build x view int -> @H = @H { x }",
                  b"fn relay x view int -> @H = @build x",
                  b"fn main = { let _ = @relay @g[0..0] }")
    compare_order(b"global g buffer int", b"fn build -> opt opt view int = @g[0..0]",
                  b"fn main = { let _ = @build () }")
    for body in (b"@g", b"return @g"):
        compare_order(b"type H = rec r opt view int", b"global g buffer @H",
                      b"fn useb f (fn -> buffer @H) = { let _ = f () }",
                      b"fn main = @useb { " + body + b" }")
    for body in (b"@g[0..0]", b"return @g[0..0]"):
        compare_order(b"global g buffer int", b"fn useb f (fn -> view int) = { let _ = f () }",
                      b"fn main = @useb { " + body + b" }")
    for kind in (b"arr 1 opt cap Memory", b"buffer 2 opt cap Memory"):
        compare_order(b"global g " + kind, b"global h " + kind,
                      b"fn main = { let _ = (if true then @g else @h).len }")
        compare_order(b"global g " + kind, b"fn id x view opt cap Memory -> view opt cap Memory = x",
                      b"fn main = {\n  let _ = @id (if true then @g else @g)\n  let _, _ = channel str 1\n}")
        compare_order(b"global g " + kind,
                      b"fn main = {\n  let _ = try map (try (if true then @g else @g)[0])\n  let _, _ = channel str 1\n}")
    compare_order(b"global g cap Memory = try memcreate 4096",
                  b"fn relay x view byte -> view byte = if true then try map @g else x",
                  b"fn main = {\n  var a = arr 1 byte\n  let _ = @relay a\n}")
    compare_order(b"global g cap Memory = try memcreate 4096", b"global h cap Memory = try memcreate 4096",
                  b"fn main = {\n  var p = try map int @g\n  p = try map int @h\n  let _ = p.len\n}")
    compare_order(b"global g cap Memory = try memcreate 4096",
                  b"fn relay x ref cap Memory -> ref cap Memory = if true then ref @g else x",
                  b"fn main = {\n  var m = try memcreate 4096\n  let _ = @relay m\n}")
    compare_order(b"global g buffer int", b"global h buffer int",
                  b"fn main = { let _ = (if true then @g else @h).len }")
    compare_order(b"global g buffer int", b"global h buffer int",
                  b"fn pick x view int, y view int -> view int = if true then x else y",
                  b"fn main = { let _ = (@pick @g[0..0] @h[0..0]).len }")
    compare_order(b"global g buffer int",
                  b"fn main = { let _ = (if true then @g else buffer int).len }")
    compare_order(b"global g buffer int", b"fn pick x view int, y view int -> view int = y",
                  b"fn relay x view int -> view int = @pick (if true then @g[0..0] else x) x",
                  b"fn main = {\n  var b = arr 2 int\n  let _ = @relay b\n}")
    for expr in (b"if true then @g[0..0] else x", b"{\n  if true then return x\n  @g[0..0]\n}",
                 b"{\n  if true then return @g[0..0]\n  x\n}"):
        compare_order(b"global g buffer int", b"fn relay x view int -> view int = " + expr,
                      b"fn main = {\n  var b = arr 2 int\n  let _ = @relay b\n}")
    compare_order(b"global g arr 2 int", b"persist h arr 2 int",
                  b"fn pick -> view int = {\n  if true then return @g[0..0]\n  @h[0..0]\n}",
                  b"fn main = {\n  var x = @pick ()\n  x = @h[0..0]\n  let _ = x.len\n}")
    choose = b"fn choose x view int, y view int -> view int = if true then x else y"
    compare_order(choose, b"fn main = {\n  var a = arr 2 int\n  {\n    var b = arr 2 int\n"
                  b"    var v = @choose a b\n    v = a[0..1]\n    let _ = v.len\n  }\n}")
    compare_order(choose, b"fn main = {\n  var a = buffer int\n  var b = arr 2 int\n"
                  b"  var v = @choose a b\n  v = a[0..1]\n  let _ = v.len\n}")
    compare_order(b"fn id x str -> str = x",
                  b'fn get -> str = {\n  var b = arr 2 str\n  for row in b {\n    let _ = row\n    return @id row\n  }\n  "none"\n}',
                  b"fn main = { let _ = @get () }")
    compare_order(b"fn first a view str, b view str -> str = if true then a[0] else b[0]",
                  b"fn main = {\n  let _ = {\n    var b = arr 2 str\n    @first b (arr 2 str)\n  }.len\n"
                  b"  let _, _ = channel str 1\n}")
    compare_order(b"fn first a view str -> str = a[0]",
                  b"fn main = {\n  let _ = {\n    let _ = 1\n    @first (if true then {\n      var b = arr 2 str\n"
                  b"      b\n    } else {\n      var c = arr 2 str\n      c[0..1]\n    })\n  }.len\n"
                  b"  let _, _ = channel str 1\n}")
    compare_order(b"fn first a view str -> str = a[0]",
                  b"fn main = {\n  let _ = {\n    let _ = 1\n    @first (arr 2 str)\n  }.len\n  let _, _ = channel str 1\n}")
    compare_order(b"type Box = rec r ref int", b"fn id x ref int -> ref int = x",
                  b"fn get -> ref int = {\n  var x = 1\n  {\n    var b = @Box { @id x }\n    b\n  }.r\n}",
                  b"fn main = { let _ = @get () }")
    compare_order(b"type Box = rec r ref int, xs buffer int", b"fn get b ref @Box -> ref int = b.r",
                  b"fn main = {\n  var x = 42\n  let _ = copy {\n    var b = @Box { r = ref x }\n    @get b\n  }\n}")
    compare_order(b"fn id x ref int -> ref int = x",
                  b"fn main = {\n  let _ = copy {\n    var b = buffer int\n    @id (push b 1)\n  }\n  let _, _ = channel str 1\n}")
    compare_order(b"type Box = rec other ref int, own int", b"fn get b ref @Box -> ref int = b.other",
                  b"fn main = {\n  var x = 1\n  var b = @Box { ref x, 2 }\n  var r = ref b.own\n"
                  b"  r = @get b\n  let _ = r\n}")
    compare_order(b"fn first x ref buffer int -> view int = x[0..1]",
                  b"fn main = {\n  let _ = {\n    var b = buffer int\n    push b 7\n    @first (ref b)\n  }[0]\n"
                  b"  let _, _ = channel str 1\n}")
    compare_order(b"type Box = rec xs buffer int", b"fn get b ref @Box -> view int = b.xs[0..1]",
                  b"fn main = {\n  let _ = {\n    var b = @Box { }\n    @get b\n  }[0]\n  let _, _ = channel str 1\n}")
    compare_order(b"fn id x str -> str = x", b"fn rows x view arr 2 byte -> view arr 2 byte = x",
                  b"fn main = {\n  var a = arr 1 arr 2 byte\n  var v = @id a[0]\n  for row in @rows a {\n"
                  b"    let _ = row\n    v = @id row\n  }\n  let _ = v\n}")
    for source in (b"@id (arr 2 int)", b"{\n  var b = buffer int\n  @id b\n}"):
        compare_order(b"fn id x view int -> view int = x", b"global g view int = " + source,
                      b"fn main = { let _ = @g }")
    compare_order(b"fn id x view int -> view int = x",
                  b"fn main = {\n  let _ = {\n    var b = buffer int\n    push b 7\n    @id b[0..1]\n  }[0]\n"
                  b"  let _, _ = channel str 1\n}")
    for kind in (b"arr 2 int", b"buffer 1 int", b"buffer int"):
        compare_order(b"fn id x view int -> view int = x",
                      b"fn main = {\n  let _ = {\n    var b = " + kind + b"\n    @id b\n  }[0]\n  let _, _ = channel str 1\n}")
    compare_order(b"fn id x view int -> view int = x",
                  b"fn main = { let _ = (if true then @id (arr 2 int) else @id (arr 2 int))[0] }")
    for arg in (b"arr 2 byte", b"buffer 1 byte"):
        compare_order(b"fn id x str -> str = x", b"fn main = { let _ = @id (" + arg + b") }")
    compare_order(b"fn id x str -> str = x",
                  b"fn main = {\n  var a = buffer 1 byte\n  let v = @id (if true then a else a)\n  let _ = v.len\n}")
    compare_order(b"fn choose x view int, y view int -> view int = if true then x else y",
                  b"fn main = {\n  var a = arr 2 int\n  let v = {\n    var b = arr 2 int\n"
                  b"    @choose a b\n  }\n  let _ = v.len\n}")
    for choice in (b"b", b"b[0..1]"):
        compare_order(b"fn id s view int -> view int = s",
                      b"fn relay p view int -> view int = {\n  var b = arr 2 int\n  var v = @id p\n"
                      b"  v = if true then " + choice + b" else p\n  v\n}",
                      b"fn main = {\n  var a = arr 2 int\n  let _ = @relay a\n}")
    for body in (b"  let v = {\n    var b = buffer 1 byte\n    push b 77\n    @relay b\n  }",
                 b"  var a = buffer 1 byte\n  var b = buffer 1 byte\n  var v = @relay a\n  v = @relay b"):
        compare_order(b"fn relay s str -> str = s", b"fn main = {\n" + body + b"\n  assert v[0] == 77\n}")
    compare_order(b"fn id s view int -> view int = s",
                  b"fn relay p view int -> view int = {\n  var a = arr 2 int\n  @id (if true then a[0..2] else p)\n}",
                  b"fn main = {\n  var a = arr 2 int\n  let _ = @relay a\n}")
    compare_order(b"fn id s view int -> view int = s",
                  b"fn relay p view int -> view int = {\n  var a = arr 2 int\n  var b = arr 2 int\n  var v = @id a\n  v = @id b\n  let _ = v.len\n  p\n}",
                  b"fn main = {\n  var a = arr 2 int\n  let _ = @relay a\n}")
    for choice in (b"if true then x else @g[0..2]", b"if true then @g[0..2] else x"):
        compare_order(b"global g arr 2 int",
                      b"fn relay x slice int, y slice int -> slice int = " + choice,
                      b"fn take x slice int -> slice int = {\n  var a = arr 2 int\n  @relay x a\n}",
                      b"fn main = {\n  var b = arr 2 int\n  let _ = @take b\n}")
    compare_order(b"global g arr 2 int",
                  b"fn choose p view int -> view int = {\n  if true then return p\n  @g[0..2]\n}",
                  b"fn relay x view int, y view int -> view int = @choose x",
                  b"fn take x view int -> view int = {\n  var a = arr 2 int\n  @relay x a\n}",
                  b"fn main = {\n  var b = arr 2 int\n  let _ = @take b\n}")
    compare_order(b"fn choose a view int, b view int -> view int = if true then a else b",
                  b"fn relay x view int, y view int -> view int = @choose x x",
                  b"fn take x view int -> view int = {\n  var a = arr 2 int\n  @relay x a\n}",
                  b"fn main = {\n  var a = arr 2 int\n  let _ = @take a\n}")
    compare_order(b'fn relay x view int, y view int -> view int, str = x, "abc"',
                  b"fn take x view int -> view int = {\n  var a = arr 2 int\n  let v, _ = @relay x a\n  v\n}",
                  b"fn main = {\n  var b = arr 2 int\n  let _ = @take b\n}")
    compare_order(b'fn literal -> str = "abc"',
                  b'fn relay x view int, y view int -> str, view int = @literal (), x',
                  b"fn take x view int -> view int = {\n  var a = arr 2 int\n  let _, v = @relay x a\n  v\n}",
                  b"fn main = {\n  var b = arr 2 int\n  let _ = @take b\n}")
    compare_order(b'fn pick p opt view byte -> str = {\n  if let z = p then return z\n  "abc"\n}',
                  b"fn relay x view int, y view int -> view int, str = x, @pick None",
                  b"fn take x view int -> view int = {\n  var a = arr 2 int\n  let v, _ = @relay x a\n  v\n}",
                  b"fn main = {\n  var b = arr 2 int\n  let _ = @take b\n}")
    for initial, last in ((b'@choose "a" "b"', b"x"), (b"x", b'@choose "a" "a"')):
        compare_order(b"fn choose a str, b str -> str = if true then a else b",
                      b"fn relay x str -> str = {\n  if true then return " + initial + b"\n  " + last + b"\n}",
                      b"fn forward x str, y str -> str = @relay x",
                      b"fn take x str -> str = {\n  var a = arr 2 byte\n  @forward x a\n}",
                      b'fn main = { let _ = @take "x" }')
    compare_order(b'fn choose s str -> opt view int, str = {\n  if true then return None, "abc"\n  None, s\n}',
                  b'fn relay x str -> str = {\n  let _, s = @choose "a"\n  if true then return s\n  x\n}',
                  b"fn forward x str, y str -> str = @relay x",
                  b"fn take x str -> str = {\n  var a = arr 2 byte\n  @forward x a\n}",
                  b'fn main = { let _ = @take "x" }')
    compare_order(b"fn choose a str, b str -> str = if true then a else b",
                  b"fn relay x str, y str -> str = {\n  var s = @choose x x\n  s = x\n  s\n}",
                  b"fn take x str -> str = {\n  var a = arr 2 byte\n  @relay x a\n}",
                  b'fn main = { let _ = @take "x" }')
    for choice, args in ((b"a", b'"b" x'), (b"b", b'x "b"'), (b"if true then a else b", b"x x")):
        compare_order(b"fn choose a str, b str -> str = " + choice,
                      b"fn relay x str, y str -> str = {\n  var s = x\n  s = @choose " + args + b"\n  s\n}",
                      b"fn take x str -> str = {\n  var a = arr 2 byte\n  @relay x a\n}",
                      b'fn main = { let _ = @take "x" }')
    optional_take = b"fn take x view byte -> opt view byte = {\n  var a = arr 2 byte\n  let v, _ = @relay x a\n  v\n}"
    byte_main = b"fn main = {\n  var b = arr 2 byte\n  let _ = @take b\n}"
    compare_order(b'fn relay x view byte, y view byte -> opt view byte, str = if true then { None, "abc" } else { x, x }',
                  optional_take, byte_main)
    compare_order(b'fn choose x view byte -> opt view byte, str = {\n  if true then return None, "abc"\n  x, x\n}',
                  b"fn relay x view byte, y view byte -> opt view byte, str = @choose x", optional_take, byte_main)
    compare_order(b"fn relay a ref arr 2 int -> slice int, int = copy a, 1",
                  b"fn take -> slice int = {\n  var c = arr 2 int\n  let p, _ = @relay c\n  p\n}",
                  b"fn main = { let _ = @take () }")
    compare_order(b"fn choose a str, b str -> str = {\n  if true then return a\n  b\n}",
                  b'fn relay x str, y str -> str = @choose x "abc"',
                  b"fn take x str -> str = {\n  var a = arr 2 byte\n  @relay x a\n}",
                  b"fn main = {\n  var a = arr 2 byte\n  let _ = @take a\n}")
    compare_order(b'fn literal -> str = "abc"',
                  b"fn choose a str, b str -> str = {\n  if true then return a\n  b\n}",
                  b"fn relay x str, y str -> str = @choose x (@literal ())",
                  b"fn take x str -> str = {\n  var a = arr 2 byte\n  @relay x a\n}",
                  b"fn main = {\n  var a = arr 2 byte\n  let _ = @take a\n}")
    for args in (b"a None", b"None a"):
        compare_order(b"fn choose a opt view int, b opt view int -> opt view int = {\n  if true then return a\n  b\n}",
                      b"fn take -> opt view int = {\n  var a = arr 2 int\n  @choose " + args + b"\n}",
                      b"fn main = { let _ = @take () }")
    compare_order(b'fn relay x str -> opt str, str = {\n  if true then return x, x\n  None, "abc"\n}',
                  b'fn main = { let _, _ = @relay "a" }')
    compare_order(b"fn relay x str -> opt str, opt ref str = {\n  if true then return x, None\n  None, None\n}",
                  b'fn main = { let _, _ = @relay "a" }')
    compare_order(b"fn relay x view T -> " + b"opt " * 63 + b"T, bool = {\n  if true then return {\n"
                  b"    let _, _ = channel str 1\n    None\n  }, true\n  None, false\n}",
                  b"fn main = {\n  var a = arr 1 arr 2 byte\n  let _, _ = @relay a\n}")
    compare_order(b"fn relay x ref arr 1 byte, y ref T -> view byte, int = {\n  if true then return x, 1\n"
                  b"  let _, _ = channel " + b"opt " * 63 + b"T 1\n  x, 1\n}",
                  b"fn main = {\n  var x = arr 1 byte\n  var y = arr 1 opt view byte\n  let _, _ = @relay x y\n}")
    for part in (b'"x"', b"arr 1 byte"):
        compare_order(b"fn relay x T, y ref U -> U, int = {\n  if true then return {\n    let _, _ = channel str 1\n"
                      b"    x\n  }, 1\n  loop { }\n}",
                      b'fn main = {\n  var y, _ = { { Some "x", 1 }, 1 }\n  let _, _ = @relay (if true then { '
                      + part + b", 1 } else { " + part + b", 1 }) y\n}")
    compare_order(b'fn relay y ref U -> int, U = {\n  if true then return 1, {\n    {\n      let _, _ = channel str 1\n'
                  b'      arr 1 byte\n    }, "x"\n  }\n  loop { }\n}',
                  b'fn main = {\n  var y, _ = { { Some "x", "x" }, 1 }\n  let _, _ = @relay y\n}')
    compare_order(b'fn relay y ref U -> U, int = {\n  if true then return {\n    {\n      let _, _ = channel str 1\n'
                  b'      1\n    }, "x"\n  }, 1\n  loop { }\n}',
                  b'fn main = {\n  var y, _ = { { 1, Some "x" }, 1 }\n  let _, _ = @relay y\n}')
    for scalar in (b"byte", b"int"):
        compare_order(b"fn relay x view T -> " + scalar + b", " + b"opt " * 63 + b"T = {\n  if true then return 1, {\n"
                      b"    let _, _ = channel str 1\n    None\n  }\n  2, None\n}",
                      b"fn main = {\n  var x = arr 1 arr 1 arr 2 byte\n  let _, _ = @relay x\n}")
    for part in (b"arr 1 byte", b'"x"'):
        compare_order(b"fn relay -> opt str, int = {\n  if true then return {\n    let _, _ = channel str 1\n    "
                      + part + b"\n  }, 1\n  None, 2\n}", b"fn main = { let _, _ = @relay () }")
    for result in (b"str", b"opt opt view byte"):
        main = b"fn main = {\n  let a, _ = @take ()\n  let _ = a\n}"
        head = b"fn take -> " + result + b", int = "
        compare_site(main, head + b'{\n  var a = copy "abc"\n  a, 1\n}\n')
        compare_site(main, head + b"@pairs ()\n", dependency=b'fn pairs -> arr byte, int = {\n  let a = copy "abc"\n  a, 1\n}\n')
    # A generic parameter may acquire a function type at specialization.
    fake = b"\x01fn fake -> (fn) = loop { }\n"
    factory = group(member(b"fake", fake))
    helper = b"\x01fn take x T, f (fn) = x ()\n"
    callee = group(member(b"take", helper))
    source = b"\x01fn main = @take (@fake ()) { }\n"
    entry = group(member(b"main", source, (b"fake", digest(factory)), (b"take", digest(callee))))
    packet = lex.unit(entry, source, callee, helper, factory, fake)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "no block to call")
    # Locals and narrowed values have a type but no literal or call edge.
    for ty, body in ((b"(fn -> int)", b"{\n  let y = @empty\n  let _ = y ()\n}"),
                     (b"opt (fn -> int)", b"{\n  let x = @empty\n  let _ = if x then x () else 0\n}")):
        data = b"\x01global empty " + ty + b"\n"
        glob = group(member(b"empty", data))
        source = b"\x01fn main = " + body + b"\n"
        entry = group(member(b"main", source, (b"empty", digest(glob))))
        packet = lex.unit(entry, source, glob, data)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "no block to call")
    # Only f consumes a literal, regardless of its position after substitution.
    for params, args in ((b"x T, f (fn)", b"(@fake ()) { @main () }"),
                         (b"f (fn), x T", b"{ @main () } (@fake ())")):
        helper = b"\x01fn take " + params + b" = f ()\n"
        callee = group(member(b"take", helper))
        source = b"\x01fn main = @take " + args + b"\n"
        entry = group(member(b"main", source, (b"fake", digest(factory)), (b"main", bytes(32)),
                             (b"take", digest(callee))))
        packet = lex.unit(entry, source, callee, helper, factory, fake)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "recursive call")
    helper = b"\x01fn take x T, a (fn), b (fn), c (fn), d (fn) = d ()\n"
    callee = group(member(b"take", helper))
    source = b"\x01fn main = @take (@fake ()) { } { } { } { }\n"
    entry = group(member(b"main", source, (b"fake", digest(factory)), (b"take", digest(callee))))
    packet = lex.unit(entry, source, callee, helper, factory, fake)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "more than 4 block parameters")
    draft = b"\x01fn draft = { }\n"
    target = group(member(b"draft", draft))
    for count in (16384, 16385):
        source = b"\x01fn main = {\n" + b"  sourceof @draft\n" * count + b"}\n"
        root = group(member(b"main", source, (b"draft", digest(target))))
        packet = lex.unit(root, source, target, draft)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 1024,
                      "sourceof exceeds" if count > 16384 else None)

    helper = source.replace(b"fn main", b"fn helper")
    callee = group(member(b"helper", helper, (b"draft", digest(target))))
    child = b"\x01fn child = @helper ()\n"
    program = group(member(b"child", child, (b"helper", digest(callee))))
    main = b"\x01fn main = { let _ = prog @child }\n"
    entry = group(member(b"main", main, (b"child", digest(program))))
    packet = lex.unit(entry, main, program, child, callee, helper, target, draft)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "sourceof exceeds")

    item = b"\x01type Item = rec x int\n"
    rec = group(member(b"Item", item))
    record_source = b"\x01const FIRST @Item = @Item { 1 }\n"
    const = group(member(b"FIRST", record_source, (b"Item", digest(rec))))
    printer = b"\x01fn printbool x T = { let _ = @FIRST }\n"
    deferred = group(member(b"printbool", printer, (b"FIRST", digest(const))))
    for count in (16383, 16384):
        main = b'\x01fn main = {\n  print "hi"\n' + b"  sourceof @draft\n" * count + b"}\n"
        entry = group(member(b"main", main, (b"draft", digest(target)), (b"printbool", digest(deferred))))
        packet = lex.unit(entry, main, target, draft, deferred, printer, const, record_source, rec, item)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 1024,
                      "record constants and sourceof" if count == 16384 else None)

    # The declaration of a deferred printer can still reach blob constants.
    alphabet = b"123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
    assets, edges, reads = [], [], []
    for i in range(1, 62):
        name = f"A{i:02}".encode()
        blob = b"1" * 31 + (b"2" if i >= 58 else b"") + bytes([alphabet[i % 58]])
        text = b"\x01const " + name + b' str = blob "' + blob + b'"\n'
        asset = group(member(name, text))
        assets.extend((asset, text))
        edges.append((name, digest(asset)))
        reads.append(b"  let _ = @" + name + b"\n")
        if i >= 60:
            printer = b"\x01fn printbool x T = {\n" + b"".join(reads) + b"}\n"
            target = group(member(b"printbool", printer, *edges))
            source = b'\x01fn main = print "hi"\n'
            root = group(member(b"main", source, (b"printbool", digest(target))))
            packet = lex.unit(root, source, target, printer, *assets)
            test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 1024,
                          "more than 60 assets" if i > 60 else None)

    for name, decl, op, reason in (
            (b"child", b"fn child x int, y int = { }", b"prog", "at most one transferable"),
            (b"child", b"fn child x ref int = { }", b"prog", "invalid program argument"),
            (b"child", b"fn child -> int = 1", b"prog", "no result"),
            (b"PIN", b"const PIN int = 1", b"sourceof", "sourceof needs a function or type"),
            (b"pin", b'const pin str = "' + b"1" * 64 + b'"', b"binary", "expected a string constant"),
            (b"PIN", b"const PIN int = 1", b"binary", "binary needs a named string"),
            (b"PIN", b'const PIN str = "' + b"0" * 64 + b'"', b"binary", "invalid binary digest"),
            (b"PIN", b'const PIN str = "' + b"F" * 64 + b'"', b"binary", "invalid binary digest")):
        if op == b"binary":
            compare_site(b"fn main = { let _ = binary @" + name + b" }", decl + b"\n", reason)
            continue
        text = b"\x01" + decl + b"\n"
        target = group(member(name, text))
        source = b"\x01fn main = { let _ = " + op + b" @" + name + b" }\n"
        entry = group(member(b"main", source, (name, digest(target))))
        packet = lex.unit(entry, source, target, text)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, reason)
    flush = b"\x01fn printflush = { }\n"
    flush_group = group(member(b"printflush", flush))
    for head, arg, reason in (
            (b"x bool = print true", b"true", "recursive call"),
            (b"x T, x T = { }", b'"literal"', "duplicate parameter")):
        printer = b"\x01fn printbool " + head + b"\n"
        edges = ((b"printbool", bytes(32)), (b"printflush", digest(flush_group))) if arg == b"true" else ()
        target = group(member(b"printbool", printer, *edges))
        source = b"\x01fn main = print " + arg + b"\n"
        root = group(member(b"main", source, (b"printbool", digest(target)), (b"printflush", digest(flush_group))))
        packet = lex.unit(root, source, target, printer, flush_group, flush)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, reason)

    # The last print crosses the call budget while still using only two printers.
    printer = b"\x01fn printint x int = { }\n"
    target = group(member(b"printint", printer))
    source = b"\x01fn main = {\n" + (b"  print" + b" 1" * 32 + b"\n") * 7944 + b"}\n"
    root = group(member(b"main", source, (b"printflush", digest(flush_group)), (b"printint", digest(target))))
    packet = lex.unit(root, source, target, printer, flush_group, flush)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, "too many calls")

    identity = b"\x01fn identity x T -> T = x\n"
    helper = group(member(b"identity", identity))
    printer = b"\x01fn printbool x T = { let _ = @identity x }\n"
    target = group(member(b"printbool", printer, (b"identity", digest(helper))))
    source = b"\x01fn main = print true\n"
    root = group(member(b"main", source, (b"printbool", digest(target)), (b"printflush", digest(flush_group))))
    packet = lex.unit(root, source, target, printer, helper, identity, flush_group, flush)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, "unbound type variable")

    # The old C checker silently omitted save. A concrete result still
    # needs a callee with every type variable bound (E011).
    save = b"\x01fn save xs buffer A = { }\n"
    helper = group(member(b"save", save))
    printer = b"\x01fn printbool x T = @save (buffer T)\n"
    target = group(member(b"printbool", printer, (b"save", digest(helper))))
    root = group(member(b"main", source, (b"printbool", digest(target)), (b"printflush", digest(flush_group))))
    packet = lex.unit(root, source, target, printer, helper, save, flush_group, flush)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, "unbound type variable")

    save = b"\x01fn save x opt A, y A = { }\n"
    helper = group(member(b"save", save))
    printer = b"\x01fn printbool x T = {\n  let xs = buffer opt T\n  @save xs[0] true\n}\n"
    target = group(member(b"printbool", printer, (b"save", digest(helper))))
    root = group(member(b"main", source, (b"printbool", digest(target)), (b"printflush", digest(flush_group))))
    packet = lex.unit(root, source, target, printer, helper, save, flush_group, flush)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, "incompatible argument")

    bad = b'\x01const BAD bool = "abc"\n'
    constant = group(member(b"BAD", bad))
    printer = b"\x01fn printbool x T = { let _ = @BAD }\n"
    target = group(member(b"printbool", printer, (b"BAD", digest(constant))))
    source = b'\x01fn main = print "literal"\n'
    root = group(member(b"main", source, (b"printbool", digest(target))))
    packet = lex.unit(root, source, target, printer, constant, bad)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, "expected a string constant")

    # A printer with no concrete call still contributes declarations.
    printer = b"\x01fn printbool x T = { let _ = @doc }\n"
    state = b"\x01type State = enum#byte Ready#0\n"
    record = group(member(b"State", state))
    doc = b"\x01persist doc @State\n"
    declaration = group(member(b"doc", doc, (b"State", digest(record))))
    target = group(member(b"printbool", printer, (b"doc", digest(declaration))))
    root = group(member(b"main", source, (b"printbool", digest(target))))
    packet = lex.unit(root, source, target, printer, declaration, doc, record, state)
    test.exchange(peer, struct.pack("<I", 0xfffffffb) + digest(root) + packet, 0, "only u32 enum tags can persist")

    doc = b"\x01persist doc packed int\n"
    declaration = group(member(b"doc", doc))
    target = group(member(b"printbool", printer, (b"doc", digest(declaration))))
    child = b'\x01fn child = print "literal"\n'
    program = group(member(b"child", child, (b"printbool", digest(target))))
    main = b"\x01fn main = { let _ = prog @child }\n"
    root = group(member(b"main", main, (b"child", digest(program))))
    packet = lex.unit(root, main, program, child, target, printer, declaration, doc)
    test.exchange(peer, struct.pack("<I", 0xfffffffb) + digest(root) + packet, 0, "packed needs an enum")

    box = b"\x01type Box A = rec value A\n"
    record = group(member(b"Box", box))
    printer = b"\x01fn printbool x T = {\n  let xs = buffer (@Box T)\n  let _ = xs[0].value\n}\n"
    target = group(member(b"printbool", printer, (b"Box", digest(record))))
    source = b"\x01fn main = print true\n"
    root = group(member(b"main", source, (b"printbool", digest(target)), (b"printflush", digest(flush_group))))
    packet = lex.unit(root, source, target, printer, record, box, flush_group, flush)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, "unbound type argument")

    for name, ty, value in (
            (b"NAME", b"bool", b'"abc"'), (b"label", b"str", b'"abc"'),
            (b"BODY", b"int", b'blob "54fYw8DMqkmLPUnQJDFWVdVVHTcdmhk1Myu81Kh6cn6K"')):
        broken = b"\x01const " + name + b" " + ty + b" = " + value + b"\n"
        target = group(member(name, broken))
        source = b"\x01fn main = print @" + name + b"\n"
        entry = group(member(b"main", source, (name, digest(target))))
        packet = lex.unit(entry, source, target, broken)
        for op in ((0xfffffffc, 0xfffffffd) if ty != b"str" else (0xfffffffc,)):
            test.exchange(peer, struct.pack("<I", op) + digest(entry) + packet, 0, "expected a string constant")
    for main, reason in (
            (b"fn main xs arr 4 int = print xs", "cannot print this type"),
            (b"fn main = print" + b" 1" * 33, "more than 32 print arguments"),
            (b"fn main = { let _ = print 1 }", "print is a statement")):
        source = b"\x01" + main + b"\n"
        entry = group(member(b"main", source))
        packet = lex.unit(entry, source)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, reason)
    broken = b"\x01global printbool int = { return }\n"
    target = group(member(b"printbool", broken))
    source = b'\x01fn main = print "literal"\n'
    entry = group(member(b"main", source, (b"printbool", digest(target))))
    packet = lex.unit(entry, source, target, broken)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "return outside function")
    record = b"\x01type Bag = rec old arr 4 byte deprecated, now str\n"
    bag = group(member(b"Bag", record))
    for rhs in (b"b.old[0..2]", b"{ b.old[0..2] }"):
        source = b"\x01fn main b @Bag = {\n  var dst = b.now\n  dst = " + rhs + b"\n  let _ = dst.len\n}\n"
        entry = group(member(b"main", source, (b"Bag", digest(bag))))
        packet = lex.unit(entry, source, bag, record)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "deprecated field")
    record = b"\x01type Bag = rec old arr 4 byte deprecated, fresh arr 4 byte\n"
    bag = group(member(b"Bag", record))
    source = b"\x01fn main b @Bag = { let _ = if true then b.old[0..2] else b.fresh[0..2] }\n"
    entry = group(member(b"main", source, (b"Bag", digest(bag))))
    packet = lex.unit(entry, source, bag, record)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "deprecated field")
    for arm in (b"b.old", b"{ b.old }"):
        source = b"\x01fn main b @Bag = { let _ = (if true then b.fresh[0..2] else " + arm + b").len }\n"
        entry = group(member(b"main", source, (b"Bag", digest(bag))))
        packet = lex.unit(entry, source, bag, record)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "deprecated field")
    record = b"\x01type Bag = rec old arr 4 byte deprecated\n"
    bag = group(member(b"Bag", record))
    for condition in (b"if let _ = ", b"if "):
        source = b"\x01fn main b @Bag = { " + condition + b"b.old[0..2] then { } }\n"
        entry = group(member(b"main", source, (b"Bag", digest(bag))))
        packet = lex.unit(entry, source, bag, record)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "deprecated field")
    for op in (b"try", b"clone", b"lend", b"drop"):
        source = b"\x01fn main b @Bag = { " + op + b" b.old[0..2] }\n"
        entry = group(member(b"main", source, (b"Bag", digest(bag))))
        packet = lex.unit(entry, source, bag, record)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "deprecated field")
    for call in (b"trim b.old[0..2]", b"push b.old[0..2] 1", b"match b.old[0..2] { _ => return }",
                 b"let _ = recordstage b.old[0..2]", b"let _ = recordeditread 1 2 b.old[0..2]"):
        source = b"\x01fn main b @Bag = { " + call + b" }\n"
        entry = group(member(b"main", source, (b"Bag", digest(bag))))
        packet = lex.unit(entry, source, bag, record)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "deprecated field")
    source = b"\x01fn main b @Bag = {\n  b.old[0..2]\n  let _ = 1\n}\n"
    entry = group(member(b"main", source, (b"Bag", digest(bag))))
    packet = lex.unit(entry, source, bag, record)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "deprecated field")
    source = b"\x01fn main b @Bag = {\n  var dst = arr 1 opt view byte\n  dst[0] = b.old\n}\n"
    entry = group(member(b"main", source, (b"Bag", digest(bag))))
    packet = lex.unit(entry, source, bag, record)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "deprecated field")
    helper = b"\x01fn store dst view view byte, src slice arr 2 byte = { dst[0] = src[0] }\n"
    callee = group(member(b"store", helper))
    source = b"\x01fn main = {\n  var dst = buffer view byte\n  let xs = arr 1 arr 2 byte\n  @store dst xs\n}\n"
    entry = group(member(b"main", source, (b"store", digest(callee))))
    packet = lex.unit(entry, source, callee, helper)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "cannot write through a slice")
    helper = b"\x01fn store dst view view byte, src str = { dst[0] = src[0] }\n"
    callee = group(member(b"store", helper))
    source = b'\x01fn main = {\n  var dst = buffer view byte\n  @store dst "abc"\n}\n'
    entry = group(member(b"main", source, (b"store", digest(callee))))
    packet = lex.unit(entry, source, callee, helper)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "incompatible assignment")
    for param, arg in ((b"view byte", b"b.old[0..2]"), (b"view T", b"b.old"),
                       (b"opt opt view T", b"b.old"), (b"T", b"b.old[0..2]")):
        helper = b"\x01fn fill v " + param + b" = { }\n"
        callee = group(member(b"fill", helper))
        source = b"\x01fn main b @Bag = @fill " + arg + b"\n"
        entry = group(member(b"main", source, (b"Bag", digest(bag)), (b"fill", digest(callee))))
        packet = lex.unit(entry, source, bag, record, callee, helper)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "deprecated field")
    for expr, reason in ((b"float = 1.0 / -0.0", "division by zero"),
                         (b"f32 = 1 % 0.0", "division by zero"),
                         (b"float = " + b"9" * 308 + b".0 * 2", "floating constant overflow")):
        decl = b"\x01const X " + expr + b"\n"
        binding = group(member(b"X", decl))
        source = b"\x01fn main = { let _ = @X }\n"
        entry = group(member(b"main", source, (b"X", digest(binding))))
        packet = lex.unit(entry, source, binding, decl)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, reason)
    unit = b"\x01const pair byte = 2\n"
    binding = group(member(b"pair", unit))
    init = b"\x01const bad int = 1@pair\n"
    bad = group(member(b"bad", init, (b"pair", digest(binding))))
    source = b"\x01fn main = { let _ = 1@bad }\n"
    entry = group(member(b"main", source, (b"bad", digest(bad))))
    packet = lex.unit(entry, source, bad, init, binding, unit)
    test.exchange(peer, struct.pack("<I", 0xfffffffb) + digest(entry) + packet, 0, "incompatible constant initializer")
    for literal, reason in ((b"0.1", "unit literal is not whole"), (b"128", "integer constant overflow")):
        compare_site(b"fn main = { let _ = " + literal + b"@pair }", b"const pair byte = 2\n", reason)
    unit = b"\x01const pair int = 2\n"
    binding = group(member(b"pair", unit))
    for expr in (b"arr @pair byte", b"buffer @pair byte", b"arr 2 arr @pair byte"):
        source = b"\x01fn main = { let _ = " + expr + b" }\n"
        entry = group(member(b"main", source, (b"pair", digest(binding))))
        packet = lex.unit(entry, source, binding, unit)
        test.exchange(peer, struct.pack("<I", 0xfffffffb) + digest(entry) + packet, 0,
                      "a unit must follow a number")
    for expr in (b"@pair", b"1@pair + @pair"):
        count = b"\x01const N int = " + expr + b"\n"
        named = group(member(b"N", count, (b"pair", digest(binding))))
        source = b"\x01fn main = { let _ = arr @N byte }\n"
        entry = group(member(b"main", source, (b"N", digest(named))))
        packet = lex.unit(entry, source, named, count, binding, unit)
        test.exchange(peer, struct.pack("<I", 0xfffffffb) + digest(entry) + packet, 0,
                      "a unit must follow a number")
    for expr, reason in (
            (b"arr int", "array needs a count"),
            (b"arr 2 cap prog0", "array element has no zero value"),
            (b"arr 0 int", "expected a positive count"),
            (b"buffer int byte", "extra type operand"),
            (b"arr 2", "missing element type"),
            (b"a[true]", "index must be an int"),
            (b"a[true..1]", "range needs int endpoints"),
            (b"a[0..false]", "range needs int endpoints"),
            (b"a.len[0]", "expected an array")):
        source = b"\x01fn main a arr 3 int = " + expr + b"\n"
        entry = group(member(b"main", source))
        packet = lex.unit(entry, source)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, reason)
    for decl, fields, reason in (
            (b" = rec x int, y int", b"1", "wrong number of fields"),
            (b" = rec x int, y int", b"x = 1, 2", "mixed field syntax"),
            (b" = rec x int, x int", b"x = 1", "duplicate field name"),
            (b" = rec x int", b"x = 1, x = 2", "duplicate field"),
            (b" = rec x int", b"y = 1", "unknown field"),
            (b" = rec x int deprecated", b"1", "deprecated field"),
            (b" = rec x byte", b"256", "integer literal out of range"),
            (b" = rec x cap prog0", b"", "E009 main:1 "),
            (b" A = rec x A, y A", b"1, true", "incompatible field"),
            (b" A = rec x A", b"", "unbound type variable")):
        record = b"\x01type Box" + decl + b"\n"
        group_box = group(member(b"Box", record))
        source = b"\x01fn main = @Box { " + (fields + b" " if fields else b"") + b"}\n"
        entry = group(member(b"main", source, (b"Box", digest(group_box))))
        packet = lex.unit(entry, source, group_box, record)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, reason)
    # A failed type match never borrows the field. A matched borrow
    # checks writability before the field's deprecation.
    for name, declaration, cap, tail, result in (
            (b"std.input.write", b"fn write d ref cap Input, bytes str -> int", b"Input", b' "event"', b"_"),
            (b"std.clipboard.device.open", b"fn open d ref cap Clipboard -> opt wchan arr byte, opt rchan arr byte",
             b"Clipboard", b"", b"_, _")):
        device = b"\x01" + declaration + b"\n"
        binding = group(member(name, device))
        for ty, reason in ((b"int", "incompatible argument"), (b"cap " + cap, "immutable binding")):
            record = b"\x01type Bag = rec old " + ty + b" deprecated\n"
            bag = group(member(b"Bag", record))
            source = b"\x01fn main b @Bag = { let " + result + b" = @" + name + b" b.old" + tail + b" }\n"
            entry = group(member(b"main", source, (b"Bag", digest(bag)), (name, digest(binding))))
            packet = lex.unit(entry, source, bag, record, binding, device)
            test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, reason)
    user = b"\x01type User = rec age int deprecated\n"
    person = group(member(b"User", user))
    for param in (b"ref int", b"ref T", b"opt ref T"):
        helper = b"\x01fn take x " + param + b" = { }\n"
        callee = group(member(b"take", helper))
        source = b"\x01fn main u @User = {\n  var v = u\n  @take v.age\n}\n"
        root = group(member(b"main", source, (b"User", digest(person)), (b"take", digest(callee))))
        packet = lex.unit(root, source, person, user, callee, helper)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, "deprecated field")

    # At 64 edges the temporary contains a handle. At 65, drop fails first.
    inner = b"\x01type A = " + b"opt " * 32 + b"cap Memory\n"
    inner_group = group(member(b"A", inner))
    for depth, reason in ((32, "discarded temporary handle"), (33, "drop needs a handle")):
        outer = b"\x01type B = " + b"opt " * depth + b"@A\n"
        outer_group = group(member(b"B", outer, (b"A", digest(inner_group))))
        helper = b"\x01fn take x @B = {\n  assert if true then x else x\n  drop x\n}\n"
        callee = group(member(b"take", helper, (b"B", digest(outer_group))))
        source = b"\x01fn main = @take None\n"
        root = group(member(b"main", source, (b"take", digest(callee))))
        packet = lex.unit(root, source, callee, helper, outer_group, outer, inner_group, inner)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, reason)

    count = b"\x01type Count = int\n"
    quantity = group(member(b"Count", count))
    for kind in (b"ref", b"opt ref"):
        ref = b"\x01type Handle = " + kind + b" @Count\n"
        handle = group(member(b"Handle", ref, (b"Count", digest(quantity))))
        helper = b"\x01fn take x @Handle = { }\n"
        callee = group(member(b"take", helper, (b"Handle", digest(handle))))
        source = b"\x01fn main x @Count = {\n  var y = x\n  @take y\n}\n"
        root = group(member(b"main", source, (b"Count", digest(quantity)), (b"take", digest(callee))))
        packet = lex.unit(root, source, quantity, count, handle, ref, callee, helper)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, "incompatible argument")
    record = b"\x01type Bag = rec old buffer int deprecated\n"
    bag = group(member(b"Bag", record))
    helper = b"\x01fn returned b ref @Bag -> view int = { b.old }\n"
    callee = group(member(b"returned", helper, (b"Bag", digest(bag))))
    source = b"\x01fn main b @Bag = {\n  var v = b\n  let _ = @returned v\n}\n"
    root = group(member(b"main", source, (b"Bag", digest(bag)), (b"returned", digest(callee))))
    packet = lex.unit(root, source, bag, record, callee, helper)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, "deprecated field")
    record = b"\x01type Data = rec memory cap Memory, cells view byte in memory\n"
    data_type = group(member(b"Data", record))
    helper = b"\x01fn take x ref T = { }\n"
    callee = group(member(b"take", helper))
    for field in (b"memory", b"cells"):
        source = b"\x01fn main d @Data = {\n  var x = d\n  @take x." + field + b"\n}\n"
        root = group(member(b"main", source, (b"Data", digest(data_type)), (b"take", digest(callee))))
        packet = lex.unit(root, source, data_type, record, callee, helper)
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(root) + packet, 0, "field only set at construction")

    def omitted(fields, deps, reason):
        record = b"\x01type Box = rec " + fields + b"\n"
        box = group(member(b"Box", record, *((name, digest(g)) for name, g, _ in deps if b"@" + name in fields)))
        source = b"\x01fn main = @Box { }\n"
        entry = group(member(b"main", source, (b"Box", digest(box))))
        packet = lex.unit(entry, source, box, record, *(item for _, g, text in deps for item in (g, text)))
        test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, reason)

    state = b"\x01type State = enum#byte A#0 | B#0\n"
    omitted(b"state @State", [(b"State", group(member(b"State", state)), state)], "duplicate enum tag")
    state = b"\x01type State = enum Good | Bad x packed int\n"
    omitted(b"s @State", [(b"State", group(member(b"State", state)), state)], "packed needs an enum")
    alias = b"\x01type Maybe A = opt A\n"
    omitted(b"x @Maybe byte", [(b"Maybe", group(member(b"Maybe", alias)), alias)], "takes no parameters")
    for span in (b"int", b"cap Memory"):
        alias = b"\x01type Bad = point " + span + b"\n"
        omitted(b"x opt @Bad", [(b"Bad", group(member(b"Bad", alias)), alias)], "named numeric span")
    omitted(b"x int in missing", [], "in needs a view")
    record = b"\x01type Box = rec x ref int\n"
    box = group(member(b"Box", record))
    source = b"\x01fn main = {\n  var i = 1\n  @Box { i }\n}\n"
    entry = group(member(b"main", source, (b"Box", digest(box))))
    packet = lex.unit(entry, source, box, record)
    test.exchange(peer, struct.pack("<I", 0xfffffffc) + digest(entry) + packet, 0, "incompatible field")
    nested = b"arr 1 " * 32
    leaf = b"\x01type Leaf = rec a " + nested + b"int\n"
    leaf_group = group(member(b"Leaf", leaf))
    deep = b"\x01type Deep = rec a " + nested + b"@Leaf\n"
    deep_group = group(member(b"Deep", deep, (b"Leaf", digest(leaf_group))))
    for fields in (b"warm @Leaf, deep @Deep", b"deep @Deep, warm @Leaf"):
        omitted(fields, [(b"Deep", deep_group, deep), (b"Leaf", leaf_group, leaf)],
                "E009 main:1 ")
    unused = b"\x01fn main = 0\n"
    reject("wrong source edge count", group(member(b"main", unused, (b"a", digest(first)))), unused, first, a)
    omitted = b"\x01fn main = @main\n"
    reject("wrong source edge count", group(member(b"main", omitted)), omitted)
    # The posted edge set and the actual one have equal cardinality.
    reject("wrong source binding", group(member(b"main", omitted, (b"a", digest(first)))), omitted, first, a)
    for left, right in (([(b"b", bytes(32))], []), ([], [(b"a", bytes(32))])):
        pair = group(member(b"a", a, *left), member(b"b", b, *right))
        selector = b"\x05" + digest(pair) + bytes(4)
        reject("disconnected source group", selector, pair, a, b)


def compare_requirements(peer, label, data):
    # Only the source pack crosses to the scanner. The ordered rows
    # and code hash stay on the host as the independent C expectation.
    count, = struct.unpack_from("<I", data)
    end = 36
    rows = []
    for _ in range(count):
        stop = data.index(b"\n", end + 33)
        rows.append((data[end:end+1], data[end+1:end+33], data[end+33:stop]))
        end = stop + 1
    snapshot = unpack(data[end:])
    root, pack, _, _ = snapshot
    actual = test.exchange(peer, struct.pack("<I", 0xfffffffa) + root + pack, 1 << 20)
    assert actual == data[4:end], (label, actual.hex(), data[4:end].hex())
    print(label, count, "direct requirements")
    return snapshot, actual[:32], rows


def requirements(peer):
    with tempfile.TemporaryDirectory() as tmp:
        tree = Path(tmp)

        def compare_rows(label, source, kinds):
            if source is not None:
                (tree / "probe.g").write_text(source + "\n")
            path, entry = ("src", "tests.hello.main") if label == "hello" else (tree, "probe.main")
            data = subprocess.check_output([test.BUILD / "snapshot", path, entry, "--requirements"])
            _, code, rows = compare_requirements(peer, label, data)
            assert sorted(r[0] for r in rows) == sorted(k.encode() for k in kinds)
            return code, rows

        compare_rows("hello", None, "")
        compare_rows("field_wrapped_alias", "type Count = int\ntype Box = rec x opt Count\n"
                     "fn main a Box = { }", "")
        compare_rows("child_specialization", """type Inner T = rec tx wchan T
fn create x T -> Inner T = { loop { } }
fn take x Inner T = { }
fn wrap x T = take (create x)
fn child = wrap "x"
fn main = { let _ = prog child; wrap 1 }""", "P")
        compare_rows("tuple_slice", "fn pair -> view int, bool = { loop { } }\nfn show ys slice T = { }\n"
                     "fn relay x T = show (buffer T)\nfn main = relay (pair ())", "")
        # An implicit printer signature reads N between two bodies of helper.
        prelude = tree / "prelude.g"
        prelude.write_text("const N int = 2\nfn helper x T = { let _ = N }\n"
                           "fn printbool x arr N byte = helper true\n"
                           'fn main = { helper 1; print "hi" }\n')
        data = subprocess.check_output([test.BUILD / "snapshot", tree, "main", "--requirements"])
        compare_requirements(peer, "printer_signature_read", data)
        prelude.unlink()
        for label, declaration, use in (
                ("unit", "const pair int = 2", "let _ = 1pair + 2pair"),
                ("count", "const X int = 2", "let _ = X; let _ = arr X byte; let _ = X")):
            compare_rows("repeat_" + label, declaration + "\nfn check x T = { let _ = x; " + use
                         + " }\nfn main = { check 1; check true }", "")
        (tree / "std").mkdir()
        (tree / "std/instance.g").write_bytes(Path("src/std/instance.g").read_bytes())
        compare_rows("received_start", """type Job = rec instance cap Instance, program cap prog byte, heap opt cap Space, data opt cap Space, input opt byte
fn main received Job = {
  var job = received
  let _, _, _ = std.instance.start_program job.instance "run" job.program 4096 job.heap job.data job.input
}""", "")

        (tree / "probe").mkdir()
        (tree / "probe/vault.g").write_text("persist k int in one\n")
        (tree / "vault.g").write_text("persist k int in two\n")
        compare_rows("distinct_stores", "fn main = { let _ = vault.k; let _ = @vault.k }", "")

        # The parent and its named children have separate storage slots.
        names = "".join(f"persist v{i} int in space{i}\n" for i in range(32))
        reads = "".join(f"let _ = v{i}; " for i in range(31))
        compare_rows("global_ref_arm", """global other opt cap Space
global g ref opt cap Space = ref other
fn main = { match g { Some m => drop m; None => { } } }""", "")
        compare_rows("variant_arm", """type Event = enum Idle | Offer m cap Memory
fn main = { match Idle { Offer m => drop m; Idle => { } } }""", "")
        compare_rows("global_scalar_arm", """type Event = enum Idle | Count n int | Offer m cap Memory
global g Event = Idle
fn main = { match g { Count n => { let _ = n }; _ => { } } }""", "")
        compare_rows("plain_callback_tuple", """fn apply f (fn -> int, int) -> int, int = f ()
fn main = { let _, _ = apply { 1, 2 } }""", "")
        compare_rows("named_mapping", """type M = rec mem cap Memory, bytes view byte in mem
fn relay v view byte -> view byte = v
fn build m cap Memory -> M = {
  let b = try map m
  M { bytes = relay b, mem = m }
}
fn main = { let _ = build (try memcreate 64) }""", "")
        compare_rows("owned_mapping", """type M = rec mem cap Memory, bytes view byte in mem
fn make -> M = {
  let mem = try memcreate 64
  let bytes = try map mem
  M { mem, bytes }
}
fn main = { let _ = make () }""", "")
        compare_rows("cleared_link", """type H = rec n int, p opt link int, slots buffer opt link int
fn passthru v opt ref int -> opt ref int = v
fn main = {
  var t = H { 1, None, buffer opt link int }
  push t.slots None
  t.slots[0] = ref t.n
  for x in t.slots { t.p = x }
  t.p = passthru None
}""", "")
        compare_rows("global_link", """type H = rec prev opt link H
global g buffer H
fn main = {
  let h = push g (H { None })
  h.prev = ref g[0]
}""", "")
        compare_rows("wide_inputs", """type H = rec r opt view int
global g buffer H
fn pick x view int, y view int, z H -> view int = if true then x else y
fn main = {
  push g (H { None })
  var b = arr 1 int
  let _ = pick b b g[0]
}""", "")
        compare_rows("persist_fits", "persist doc arr 1048487 byte\nfn main = { let _ = doc }", "")
        resized = "".join(f"persist v{i} arr byte\n" for i in range(33))
        uses = "".join(f"let _ = v{i}; " for i in range(32))
        compare_rows("resized_split", resized + "fn child = { let _ = v32 }\n"
                     + "fn main = { " + uses + "let _ = prog child }", "P")
        compare_rows("persist_split", names + "fn child = { let _ = v31 }\n"
                     + "fn main = { " + reads + "let _ = prog child }", "P")
        for label, kind in (("zero", "enum#u32 Ready#1"), ("tag", "enum#byte Ready#0")):
            compare_rows("persist_child_" + label, f"type State = {kind}\npersist doc State\n"
                         "fn child = { let _ = doc }\nfn main = { let _ = prog child }", "P")
        compare_rows("persist_child", """type State T = rec value T, count int
persist doc State int in shared
fn child = { doc.count = doc.count + 1 }
fn main = { let _ = prog child }""", "P")

        # Hash the child before separating the parent's executable.
        # Its printer is absent from the parent's live calls.
        prelude = tree / "prelude.g"
        prelude.write_text('fn printflush = { }\nfn printint x int = { }\n'
                           'const PIN str = "' + "1" * 64 + '"\nfn printbool x T = { let _ = binary PIN }\n')
        compare_rows("print_split", "fn main = { let _, y = { 1, true }; print y }", "B")
        compare_rows("print_join", "fn main = { let _, y = if true then { 1, true } else { 2, false }; print y }", "B")
        compare_rows("print_forward_pair", """fn id x T -> T = x
fn pair -> int, bool = 1, true
fn main = { let _, y = id (pair ()); print y }""", "B")
        compare_rows("print_slice_pair", """fn first xs slice T -> T, int = xs[0], 0
fn main = { let xs = arr 1 bool; let y, _ = first xs; print y }""", "B")
        (tree / "lib").mkdir()
        (tree / "lib/data.g").write_text("fn pair xs arr 1 T -> arr 1 T, int = xs, 0\n")
        compare_rows("print_array_pair",
                     "fn main = { let xs = arr 1 bool; let ys, _ = lib.data.pair xs; print ys[0] }", "B")
        compare_rows("print_forward_second", """fn pair x T -> int, T = 0, x
fn show p T = { let _, y = p; print y }
fn forward x T = show (pair x)
fn main = forward true""", "B")
        compare_rows("print_array_relay", """fn first xs slice T -> T, int = xs[0], 0
fn relay xs arr 1 T = { let y, _ = first xs; print y }
fn main = relay (arr 1 bool)""", "B")
        for parent, child_arg, kinds in (("true", "1", "PB"), ("1", "true", "P")):
            compare_rows("print_forward_split_" + parent, f"""fn pair x T -> int, T = 0, x
fn show p T = {{ let _, y = p; print y }}
fn forward x T = show (pair x)
fn child = forward {child_arg}
fn main = {{ let _ = prog child; forward {parent} }}""", kinds)
        compare_rows("print_unwrap", "fn main x opt bool = print (try x)", "B")
        compare_rows("print_option_arm", """fn show x opt T = match x { Some v => print v; None => { } }
fn main = show (Some true)""", "B")
        compare_rows("print_enum_arm", """type Event A = enum Idle | Data n int, value A
fn show x Event T = match x { Data _ v => print v; Idle => { } }
fn main = show (Data { 1, true })""", "B")
        compare_rows("print_option_result", """fn wrap x T -> opt T = Some x
fn main = { if let v = wrap true then print v }""", "B")
        compare_rows("print_option_argument", """fn show x opt T = { if let v = x then print v }
fn main = show (Some true)""", "B")
        aliases = "".join(f"let z{i+1} = if true then z{i} else z{i}; " for i in range(12))
        for label, body in (("direct", "show (Some (loop { })) true"),
                            ("local", "{ let z = Some (loop { }); show z true }"),
                            ("split", "{ let pair, _ = { { Some (loop { }), 1 }, 2 }; let z, _ = pair; show z true }"),
                            ("shared", "{ let z0 = Some (loop { }); " + aliases + "show z12 true }")):
            compare_rows("print_option_" + label,
                         "fn show x opt T, y T = print y\nfn main = " + body, "B")
        compare_rows("print_option_id", """fn id x T -> T = x
fn show x opt T, y T = print y
fn main = show (id (Some (loop { }))) true""", "B")
        for parent, child_arg, kinds in (("true", "1", "PB"), ("1", "true", "P")):
            compare_rows("print_option_split_" + parent, f"""fn show x opt T, y T = print y
fn child = show (Some (loop {{ }})) {child_arg}
fn main = {{ let _ = prog child; show (Some (loop {{ }})) {parent} }}""", kinds)
        compare_rows("print_option_inferred", """fn choose x opt T, y T -> T = y
fn main = print (choose (Some (loop { })) true)""", "B")
        compare_rows("print_other", "fn main = { let x, _ = { 1, true }; print x }", "")
        child = 'fn child = print "hi"\nfn main = { let _ = prog child }'
        prelude.write_text("fn printint x int = { }\n")
        first, rows = compare_rows("prog_print", child, "P")
        prelude.write_text("fn printint x int = { let _ = 1 }\n")
        second, more = compare_rows("prog_print_edit", child, "P")
        assert first != second and rows[0][1] != more[0][1]
        prelude.unlink()

        first, rows = compare_rows("prog_comment", """-- first
fn child = { }
fn main = { let _ = prog child }""", "P")
        second, more = compare_rows("prog_edit", """-- changed
fn child = { }
fn main = { let _ = prog child }""", "P")
        assert first == second and rows == more
        pin = rows[0][1].hex()
        changed, _ = compare_rows("prog_body", """fn child = { let _ = true }
fn main = { let _ = prog child }""", "P")
        assert first != changed
        chain = "const N0 int = 1\n" + "".join(f"const N{i} int = N{i-1}\n" for i in range(1, 64))
        for kind in ("arr", "buffer"):
            compare_rows("prog_nested_" + kind, chain + f"""fn leaf x {kind} N63 byte = {{ }}
fn child = {{ let _ = prog leaf }}
fn main = {{ let _ = prog child }}""", "P")
        compare_rows("prog_direct_signature", chain + """type Job = rec data arr N0 byte
type Big = rec data arr N63 byte
fn entry x prog Job = { }
fn get -> prog prog Job = prog entry
fn warm x prog Big = { }
fn child = { let _ = get (); let _ = prog warm }
fn main = { let _ = prog child }""", "P")
        compare_rows("prog_deferred_order", chain + """type Job = rec data arr N0 byte
type Big = rec data arr N63 byte
type Warm = prog Job
type Cold = prog Big
fn a x Cold = { }
fn z x Warm = { }
fn main = { let _ = prog z; let _ = prog a }""", "PP")
        compare_rows("prog_deferred_boot", chain + """type Job = rec data arr N63 byte
type Queue = prog Job
fn warm x arr N0 byte = { }
fn later = { let _ = prog warm }
fn next = { let _ = prog later }
fn child x Queue = { let _ = prog next }
fn middle = { let _ = prog child }
fn main = { let _ = prog middle }""", "P")
        # The child contributes code to the hash but runs its own initializers.
        for label, init in (("child_suspend", "global init int = { yield (); 2 }"),
                            ("child_wait", "fn get -> int = { yield (); 2 }\nglobal init int = get ()")):
            compare_rows(label, init + """
fn child = { let _ = init }
fn main = { let _ = prog child }""", "P")
        compare_rows("spawn_unit", """fn child = { }
fn main = { let _ = spawn prog child }""", "P")
        compare_rows("spawn_received", """fn main p cap prog byte = { let _ = spawn prog p "worker" 1 }""", "")
        compare_rows("spawn_borrow", """fn main p prog byte = { let _ = spawn prog p 1 }""", "")
        compare_rows("spawn_record", """type Job = rec count byte
persist state byte in shared
fn child x Job = { state = x.count }
fn main = { let _ = spawn prog child (Job { count = 1 }) in shared }""", "P")
        compare_rows("spawn_local", """fn child x byte = { }
fn main = { let p = prog child; let _ = spawn prog p 1; let _ = spawn prog child 2 }""", "P")
        compare_rows("spawn_global", """fn child = { }
global p prog0 = prog child
fn main = { let _ = spawn prog p "loop" }""", "P")
        compare_rows("spawn_generic", """fn a x bool = { }
fn b x byte = { }
fn run p prog T, x T = { let _ = spawn prog p x }
fn main = { run (prog a) true; run (prog b) (byte 1) }""", "PP")
        compare_rows("spawn_alias", """type Count = int
fn child x Count = { }
fn main = { let _ = spawn prog child 1 }""", "P")
        compare_rows("spawn_field", """type Job = rec p prog0
fn main x Job = { let _ = spawn prog x.p }""", "")
        compare_rows("spawn_pin", """const PIN str = "1111111111111111111111111111111111111111111111111111111111111111"
fn child = { }
fn main = { let _ = binary PIN; let _ = spawn prog child }""", "BP")
        first, _ = compare_rows("bedrock_literal", 'fn main = { bedrock "' + "1" * 64 + '" }', "")
        second, _ = compare_rows("bedrock_changed", 'fn main = { bedrock "' + "2" * 64 + '" }', "")
        assert first != second
        compare_rows("bedrock_name", 'const PIN str = "' + "1" * 64 + '"\nfn main = { bedrock PIN }', "")
        compare_rows("bedrock_binary", 'const PIN str = "' + "1" * 64 + '"\nfn main = { bedrock PIN; let _ = binary PIN }', "B")
        compare_rows("prog_received", "fn main x cap prog byte = { }", "")
        compare_rows("prog_helper", """fn child x byte = { }
fn helper x T = { let _ = prog child }
fn main = { helper true; helper 1 }""", "P")
        compare_rows("prog_alias_cycle", """type Count = int
fn save x T = { let _ = prog child }
fn wrap x T = save x
fn child = save 1
fn main x Count = { wrap x; let _ = prog child }""", "P")
        compare_rows("prog_self", "fn main = { let _ = prog main }", "P")
        compare_rows("prog_cycle", """fn child = { let _ = prog main }
fn main = { let _ = prog child }""", "P")
        compare_rows("prog_separate", """fn leaf = { }
fn child = { let _ = prog leaf }
fn main = { let _ = prog child }""", "P")
        compare_rows("prog_called", """fn leaf = { }
fn child = { let _ = prog leaf }
fn main = { let _ = prog child; child () }""", "PP")
        compare_rows("binary", f'''const PIN str = "{pin}"
fn main = {{ let _ = binary PIN }}''', "B")
        compare_rows("binary_separate", f'''const PIN str = "{pin}"
fn child = {{ let _ = binary PIN }}
fn main = {{ let _ = prog child }}''', "P")
        compare_rows("binary_called", f'''const PIN str = "{pin}"
fn child = {{ let _ = binary PIN }}
fn main = {{ let _ = prog child; child () }}''', "PB")
        compare_rows("prog_order", '''fn z = { }
fn a = { }
fn b = { }
fn main = { let _ = prog z; let _ = prog b; let _ = prog a }''', "PPP")
        (tree / "a.g").write_text("fn child = { }\n")
        (tree / "b.g").write_text("fn child = { }\n")
        _, both = compare_rows("prog_and_pin", f'''const SECOND str = "{pin}"
const FIRST str = "{pin}"
fn main = {{
    let _ = binary SECOND
    let _ = prog b.child
    let _ = prog a.child
    let _ = binary FIRST
}}''', "PB")
        assert both[0][1] == both[1][1] == bytes.fromhex(pin)


def instances(peer):
    from itertools import product
    calls = "; ".join("wrap " + " ".join(row) for row in product(("x", "1"), repeat=6))
    hashes = {}
    runtime_rows = {}
    hashed_instances = 0
    invoke = "fn invoke f (fn -> T) -> T = { let v = f (); print v; v }\n"
    deep = "const N0 int = 1\n" + "".join(f"const N{i} int = N{i-1}\n" for i in range(1, 64))
    deep += "type Job = rec data arr N63 byte\ntype Queue = wchan Job\n"
    # A shared tuple can have more paths than tokens. None feeds a printer.
    quiet = "let x0 = Some (loop { }); "
    quiet += "".join(f"let x{i}, _ = {{ {{ x{i-1}, x{i-1} }}, 0 }}; " for i in range(1, 18))
    quiet += "let a0, b0 = x17; "
    quiet += "".join(f"let a{i}, b{i} = match 1 {{ 0 => a{i-1}; _ => b{i-1} }}; " for i in range(1, 17))
    with tempfile.TemporaryDirectory() as tmp:
        tree = Path(tmp)
        (tree / "sys").mkdir()
        (tree / "std").mkdir()
        (tree / "std.g").write_text("fn blit dst view byte, src str\n")
        for device in ("mailbox", "input", "display", "atomic", "clipboard/device", "crypto",
                       "binary_cache", "space", "replica", "kvts", "instance"):
            path = Path("std", device + ".g")
            (tree / path).parent.mkdir(exist_ok=True)
            (tree / path).write_bytes((Path("src") / path).read_bytes())
        runtime = """fn main data arr 31 byte = {
  var dst = data
  sys.runtime.memcpy dst "abcdefghijklmnopqrstuvwxyz12345"
  let _ = sys.runtime.memcmp dst data
  sys.runtime.memset dst 0
}"""
        for label, source in (
                ("erased_limit", f"""type Count = int
fn save a, b, c, d, e, f = {{ let _ = "{'a' * 300000}" }}
fn wrap a, b, c, d, e, f = save a b c d e f
fn main x Count = {{ {calls} }}"""),
                ("block_unbound", """fn ignore cb (fn (fn opt link arr arr int)) = { }
fn main = ignore { it None }"""),
                ("block_never", """fn take cb (fn opt link arr arr int) = cb (loop { })
fn main = take { }"""),
                ("block_siblings", """fn second a (fn), b (fn) = b ()
fn again f (fn) = second { again { main () } } { f () }
fn main = again { }"""),
                ("block_reuse", """fn invoke f (fn) = f ()
fn ignore f (fn) = { }
fn again f (fn) = ignore { invoke { f () }; again { } }
fn main = again { }"""),
                ("block_local", """fn ignore f (fn (fn)) = { }
fn main = ignore { it () }"""),
                ("block_enclosing", """fn ignore f (fn) = { }
fn again f (fn) = ignore { again { } }
fn main = again { }"""),
                ("block_self", """fn ignore f (fn) = { }
fn again f (fn) = ignore { again { f () } }
fn main = again { }"""),
                ("ignored_block", """fn ignore f (fn) = { }
fn main = ignore { main () }"""),
                ("named_block", """type Unary = (fn int -> int)
fn invoke f Unary -> int = f 3
fn main = { let _ = invoke { it } }"""),
                ("block_alias", """type Count = int
fn save x T = { }
fn wrap x Count, f (fn) = { save x; f () }
fn helper = save 1
fn main x Count = { wrap x { }; helper () }"""),
                ("mixed_alias", """type Count = int
fn save x T = { }
fn wrap x T = save x
fn helper = save 1
fn main x Count = { wrap x; helper () }"""),
                ("forward_alias", """type Count = int
fn save x T = { }
fn wrap x T = save x
fn main x Count = { wrap x; wrap 1 }"""),
                ("direct_alias", """type Count = int
fn save x T = { }
fn main x Count = { save x; save 1 }"""),
                ("store_point", """type Tick = int
type Beat = point Tick
fn store dst view int, x Beat = { dst[0] = x }
fn main x Beat = { var a = arr 2 int; store a x }"""),
                ("store_named_option", """type Maybe = opt byte
fn store dst view Maybe = { dst[0] = 1 }
fn main = { var a = arr 2 Maybe; store a }"""),
                ("store_option", """type Pos = int
fn store dst view opt int, x Pos = { dst[0] = x }
fn main x Pos = { var a = arr 2 opt int; store a x }"""),
                ("loop_named", """type Pos = int
fn update dst view int, n Pos = { for i in 0..n { dst[i] = n } }
fn main n Pos = { var dst = arr 2 int; update dst n }"""),
                ("arithmetic", """fn ns ticks int, freq int -> int = ticks / freq * 1000000000 + ticks % freq * 1000000000 / freq
fn mask x u32 -> u32 = (x << 2 | x >> 3) & 255 ^ 1
fn main x int = {
  let _ = ns (-x) 2
  let _ = mask (1 + 2)
}"""),
                ("quantities", """type Length = int
fn area x Length -> int = (2 * x + x * 3) / x
fn total x Length, n int -> Length = (x / n + (1 + 2)) % x
fn literal -> Length = 2 * (3 + 4)
fn main x Length = { let _ = total (literal ()) (area x) }"""),
                ("points", """type Tick = int
type Moment = point Tick
fn gap a Moment, b Moment -> Tick = a - b
fn offset a Moment, b Tick -> Moment = b + a - 1
fn epoch -> Moment = 1 + 2
fn main a Moment = {
  let b = offset a (gap a (epoch ()))
  let _ = a >= b
  let _ = (1 + 2) < b
  let _ = b + (1 + 2)
}"""),
                ("loop_exit", """fn main x bool = {
  loop { if x then continue else break }
  while x { for _ in 0..2 { break }; continue }
}"""),
                ("loop_never", """fn forever -> int = loop { loop { break }; continue }
fn main x bool = { let _ = if x then forever () else 42 }"""),
                ("assign_local", """fn main x u32 = {
  var n = x
  n = 3
  while n > 0 { n = n - 1 }
}"""),
                ("assign_ref", """fn edit a ref byte = {
  a = 1
  var dst = a
  dst = a
  dst = 255
}
fn main = { var x = arr 2 byte; edit x[0] }"""),
                ("assign_named", """type Slot = ref byte
fn edit a Slot = { a = 255 }
fn main = { var x = arr 2 byte; edit x[0] }"""),
                ("assign_view", """fn pick a view byte = {
  var dst = a
  dst = a
  dst[0] = 1
}
fn main = { var x = arr 2 byte; pick x }"""),
                ("try_value", """fn unwrap x opt T -> T = try x
fn main = { try unwrap (Some true); let _ = unwrap (Some 42) }"""),
                ("try_memory", """fn main = {
  let m = try memcreate 4096
  let bytes = try map m
  try randombytes bytes
  write bytes
}"""),
                ("try_recv", "fn main rx rchan bool = { try try recv rx }"),
                ("atomic_bytes", """fn main = {
  var buf = arr 8 byte
  std.blit buf "abcdefgh"
  std.atomic.store buf 0 (u32 1)
  let old = std.atomic.add buf 0 (u32 2)
  assert std.atomic.cas buf 0 (old + 2) 5
  std.atomic.fence ()
  let _ = std.atomic.swap buf 0 old
  assert std.atomic.load u32 buf 0 == old
}"""),
                ("atomic_letter", """type Count = u32
fn read xs str, x T -> T = std.atomic.load T xs 0
fn main x Count = { let _ = read "abcd" x }"""),
                ("mail_post", """fn put tx wchan T, item T -> bool = std.mailbox.post tx item
fn main = { let tx, _ = channel byte; assert put (clone tx) (byte 1); assert std.mailbox.post tx 2 }"""),
                ("mail_gift", """fn main ch wchan arr byte = {
  let tx, _ = channel bool
  try sendraw ch "handle" tx
  let m = try memcreate 16
  try sendraw ch "memory" (Some m)
}"""),
                ("mail_packet", """fn main m cap Mailbox = {
  let tx, rx = std.mailbox.packets m
  var stream = rx
  assert std.mailbox.valid stream
  try sendraw tx "hello" None
  let p = try recv stream
  assert p.size > 0
}"""),
                ("mail_offer", """fn main m cap Mailbox = {
  let writer, reader = std.mailbox.split arr byte m
  var tx = writer
  var rx = reader
  let result, _ = std.mailbox.offer tx "head"
  assert std.mailbox.prefetch rx result
  let _ = std.mailbox.submit tx "payload"
  var results = arr 2 int
  assert std.mailbox.submit_many tx "ab" 1 results
}"""),
                ("mail_share", """fn main m cap Memory = {
  var storage = m
  let tx, _ = channel int
  var out = tx
  let _ = std.mailbox.share out "data" storage
}"""),
                ("device_split", """type Notice = rec value byte
fn take x T = { }
fn main m cap Mailbox = {
  let tx, rx = std.mailbox.split Notice m
  take tx
  take rx
}"""),
                ("device_letter", """fn pair x T, m cap Mailbox -> wchan T, rchan T = std.mailbox.split T m
fn main m cap Mailbox = { let _, _ = pair 1 m }"""),
                ("instance_generic", """type Choice T = rec entry opt cap prog T
type Pair = rec first Choice int, second Choice bool
fn install authority ref cap Instance, choice ref Choice T = {
  let _ = std.instance.open_boot authority "header" choice.entry
}
fn main input cap Instance = {
  var authority = input
  var pair = Pair { }
  install authority pair.first
  install authority pair.second
}"""),
                ("instance_open", """type Choice = rec entry opt cap prog byte
fn main authority cap Instance = {
  var instance = authority
  var choice = Choice { }
  let _ = std.instance.open_boot instance "header" choice.entry
  let _, _, _ = std.instance.spaces instance "home"
  let _ = std.instance.changes ()
  let _ = std.instance.identity ()
  var dst = arr 64 byte
  let _ = std.instance.inspect instance 1 0 0 dst
  let _ = std.instance.stop instance 1 2
}"""),
                ("instance_start", """type Job = rec authority cap Instance, image cap Memory, assets opt cap Memory, heap opt cap Space, data opt cap Space, input opt int
fn main received Job = {
  var job = received
  let _, _, _ = std.instance.start job.authority "label" job.image 128 job.assets 4096 job.heap job.data job.input
}"""),
                ("instance_tuple", """type Job = rec authority cap Instance, image cap Memory, assets opt cap Memory, heap opt cap Space, data opt cap Space
fn pair -> int, bool = 1, true
fn main received Job = {
  var job = received
  var input = Some (pair ())
  let _, _, _ = std.instance.start job.authority "label" job.image 128 job.assets 4096 job.heap job.data input
}"""),
                ("instance_start0", """type Job = rec authority cap Instance, image cap Memory, assets opt cap Memory, heap opt cap Space, data opt cap Space
fn main received Job = {
  var job = received
  let _, _, _ = std.instance.start0 job.authority "label" job.image 128 job.assets 4096 job.heap job.data
}"""),
                ("space_io", """fn main grant cap Space = {
  var space = grant
  var page = arr 128 byte
  let _ = std.space.read space 0 page
  let _ = std.space.write space 1 page
}"""),
                ("cache_io", """fn main key arr 32 byte = {
  let n, m = std.binary_cache.read key
  var binary = try m
  var assets = memcreate 4096
  let _ = std.binary_cache.assets binary n assets 0
}"""),
                ("replica_owner", """fn main stream rchan std.replica.Boot = {
  let _ = std.replica.adapt stream
  var dst = arr 32 byte
  let _ = std.replica.open "key" dst true
  let _, gen = std.replica.root "id" dst
  let tx, _ = channel arr byte
  var port = tx
  let _ = std.replica.publish port gen dst
  let _ = std.replica.limits "budget"
  let _ = std.replica.flush ()
  let _ = std.replica.retire "id"
  let _ = std.replica.read "key" dst
  let _ = std.replica.write "key" dst
  let _, _ = std.replica.usage "key"
}"""),
                ("replica_grant", """fn main grant cap Space = {
  var space = grant
  var dst = arr 32 byte
  let _ = std.replica.selected space dst
  let _ = std.kvts.selected space dst true
  std.replica.unwatch ()
  let _ = std.replica.identify space
}"""),
                ("replica_restrict", "fn main grant cap Space = { let _ = std.replica.restrict grant }"),
                ("kvts_ops", """fn main = {
  var dst = arr 32 byte
  let _ = std.kvts.reset "key"
  let _ = std.kvts.insert "key"
  let _ = std.kvts.begin false
  let _ = std.kvts.feed dst
  let _, _ = std.kvts.next dst
  let _ = std.kvts.pull "id"
  let _ = std.kvts.snapshot "id" true
  std.kvts.cancel ()
}"""),
                ("device_frames", """fn main d cap Display = {
  if let pixels = std.display.map d 0 then pixels[0] = 0
  let _ = std.display.present d 0
}"""),
                ("device_input", """fn main input cap Input = {
  var device = input
  assert std.input.caret device 1 2 0.1 0.2 0.3 0.4
  let _ = std.input.write device "event"
}"""),
                ("device_clipboard", """fn main clipboard cap Clipboard = {
  var device = clipboard
  let tx, rx = std.clipboard.device.open device
  assert tx
  assert rx
}"""),
                ("device_crypto", """fn main = {
  let key = arr 176 byte
  let data = arr 16 byte
  let bytes = std.crypto.aes key data
  let words = std.crypto.ghashmul 0 1 2 3
  assert bytes.len == 16 && words.len == 2
}"""),
                ("device_info", """type Mode = rec width u32, height u32
fn take x T = { }
fn main d cap Display = take (std.display.info Mode d)"""),
                ("device_events", """fn take x T = { }
fn main = { take (std.input.events arr 4 byte); take (std.display.frames int) }"""),
                ("ref_local", """fn set x ref T, value T = { x = value }
fn main = { var x = 0; let r = ref x; set (ref r) 1; assert copy r == 1 }"""),
                ("ref_retarget", "fn main = { var xs = arr 2 int; var r = ref xs[0]; r = ref xs[1]; assert copy r == 0 }"),
                ("ref_index", """type Page = rec cells arr 2 byte
global pages arr 2 Page
fn get -> ref byte = ref pages[0].cells[1]
fn main = { let p = ref (get ()); p = 255 }"""),
                ("print_held", """fn separate a ref buffer byte = { print (copy a) { trim a; 1 } }
fn main = {
  var a = buffer byte
  var b = buffer byte
  var c = buffer byte
  print (if true then a[0..0] else if false then b[0..0] else a[0..0]) { trim c; 1 }
  print { var x = buffer byte; x } { var y = buffer byte; trim y; 1 }
  separate a
}"""),
                ("print_ref_view", """fn get xs view T -> ref T = ref xs[0]
fn main = { var xs = arr 2 int; let r = get xs; r = 3; print (copy (ref xs[0])) }"""),
                ("ref_select", """type Item = rec a int, b int
fn read x ref Item -> int = (ref x).a
fn main = { var i = Item { }; let p = ref i; p.b = read p }"""),
                ("copy_ref", """fn read x ref T -> T = copy x
fn main = { var x = true; assert read x }"""),
                ("copy_field", """type Bag = rec owner obj int, n int
fn get -> ref Bag = { loop { } }
fn main = { let _ = (copy (get ())).n }"""),
                ("copy_old", """type Bag = rec old arr 4 byte deprecated
fn main b Bag = { let _ = copy b.old[0..2] }"""),
                ("copy_owned", """fn own x slice T -> arr T = copy x
fn main = { let a = own "hello"; let b = copy a[1..3]; write b }"""),
                ("copy_view", """fn bytes data view byte -> arr byte = copy data
fn main = { var a = arr 4 byte; write (bytes a) }"""),
                ("typed_record", """type Reply = rec id int
fn main data arr 8 byte = { let _ = decode Reply data }"""),
                ("typed_link", """type Target = link ref str
fn main = { let _ = decode Target "x" }"""),
                ("typed_enum", """type Mode = enum Off | On
fn main = { let _, _ = channel Mode 2; let _ = buffer Mode }"""),
                ("typed_box", """type Box T = rec value T
fn make x T = { let _ = arr 2 (Box T); let _, _ = channel (Box T) }
fn main = { make true; make 1 }"""),
                ("try_join", """type Box T = rec x T
type Item = rec y int
fn make -> Item = Item { 0 }
fn main = { let _ = Box { x = try (if true then make () else Some (make ())) } }"""),
                ("typed_reused", """type Box A = rec value A
fn wrap x T -> Box T = Box { value = x }
fn main = { let _ = wrap 1; let _, _ = channel (Box int) }"""),
                ("nested_sibling", """type Node = rec next opt link int
fn main y int = { let x, _ = { Node { next = None }, Some ({ y, 1 }) }; let _ = encode x }"""),
                ("copy_fresh_reference", """type Node = rec next opt link int
type Box = rec item opt ref Node
fn main = {
  var n = Node { next = None }
  var box = Box { Some (ref n) }
  let held = Some ({ copy (ref box.item), Node { next = None } })
  let _, x = select { default => try held }
  let _ = encode x
}"""),
                ("copy_reference_root", """fn main xs arr opt link int = {
  var y = xs
  var h = Some (ref y)
  let p = if true then ref y else try (copy ref h)
  let _ = encode (copy p)
}"""),
                ("copy_diverge", 'fn main x arr opt link int = { var y = x; let _ = encode (copy (if true then ref y else panic "a")) }'),
                ("copy_none_block", "fn main x arr opt link int = { var y = x; let r = if true then Some (ref y) else { None }; if let p = r then { let _ = encode (copy p) } }"),
                ("copy_match", "fn main x arr opt link int = { var y = x; let r = if true then ref y else (match 0 { 0 => ref y; _ => ref y }); let _ = encode (copy r) }"),
                ("copy_select", "fn main x arr opt link int = { var y = x; let r = if true then ref y else (select { default => ref y }); let _ = encode (copy r) }"),
                ("copy_none", "fn main x arr opt link int = { var y = x; let r = if true then Some (ref y) else None; if let p = r then { let _ = encode (copy p) } }"),
                ("copy_alias", "fn main x arr opt link int = { var y = x; let r = ref y; var s = r; let _ = encode (copy (if true then r else s)) }"),
                ("copy_option", "fn main x arr opt link int = { var y = x; if let r = Some (ref y) then { let _ = encode (copy r) } }"),
                ("projected_root", """type Box = rec data arr 2 byte, xs arr opt link int
fn main x arr opt link int = {
  var y = Box { arr 2 byte, x }
  let r, _ = { ref y, (if true then "a" else y.data) }
  let _ = encode (copy (if true then ref y else r))
  let s, _ = { ref y, (copy ref y.data)[0..1] }
  let _ = encode (copy (if true then ref y else s))
}"""),
                ("indexed_root", """fn main x arr opt link int = {
  var y = x
  let r, _ = { ref y, y[0] }
  let _ = encode (copy (if true then ref y else r))
}"""),
                ("tuple_same_root", """const WORD str = "a"
type List = rec item view opt link int
fn main x arr opt link int = {
  var y = x
  let r, _ = { ref y, 1 }
  let p = if true then ref y else r
  let _ = encode (copy p)
  let _, s = { WORD, ref y }
  let q = if true then ref y else s
  let _ = encode (copy q)
  let u, _ = { ref y, List { item = (if true then y else y[0..1]) } }
  let v, _ = { ref y, List { item = y[0..y.len] } }
  let _ = encode (copy (if true then ref y else v))
  let _ = encode (copy (if true then ref y else u))
}"""),
                ("copy_local", "fn main x arr opt link int = { var y = x; let r = ref y; let _ = encode (copy r) }"),
                ("copy_join", "fn main x arr opt link int = { var y = x; let _ = encode (copy (if true then ref y else ref y)) }"),
                ("fresh_reference_field", """type Node = rec next opt link int
type Box = rec item opt opt ref Node
type Wrap = rec box Box
fn main = {
  var n = Node { next = None }
  let w = Wrap { Box { Some (Some (ref n)) } }
  let b = w.box
  let held = Some ({ b.item, Node { next = None } })
  let _, x = select { default => try held }
  let _ = encode x
}"""),
                ("cached_choice_field", "type Node = rec next opt link int\n"
                 "type Tail = rec inner " + "opt " * 32 + "buffer int\n"
                 "type Box = rec item ref Node, node Node, x " + "opt " * 31 + "Tail\n"
                 "type Wrap = rec box Box\n"
                 "fn main = { let _ = Tail { }; var n = Node { next = None }; let w = Wrap { box = Box { item = ref n } }; "
                 "let held = Some ({ (if true then w.box else w.box).item, Node { next = None } }); "
                 "let _, x = select { default => try held }; let _ = encode x }"),
                ("fresh_choice_field", """type Node = rec next opt link int
type Box = rec item ref Node, other buffer Node
type Wrap = rec box Box
fn main = {
  var n = Node { next = None }
  let w = Wrap { Box { ref n, buffer Node } }
  let held = Some ({ (if true then w.box else w.box).item, Node { next = None } })
  let _, x = select { default => try held }
  let _ = encode x
}"""),
                ("fresh_reference", """type Node = rec next opt link int
fn main = {
  var n = Node { next = None }
  let held = Some ({ ref n, Node { next = None } })
  let _, x = if true then try held else try held
  let _ = encode x
}"""),
                ("read_whole", """type Node = rec next opt link int
fn main xs arr Node = { let _ = xs[0].next; let _ = (try (Some xs[0])).next }"""),
                ("generic_tuple_branch", """fn run cb (fn -> opt int, T) = { let _, _ = cb () }
fn main = run { if true then { Some 1, 1 } else { None, 1 } }"""),
                ("inferred_tuple_borrow", """type Node = rec next opt link int
type Wrap = rec xs arr 3 Node
fn pair w ref Wrap -> view Node, int = try (Some (if true then { w.xs, 1 } else { w.xs[0..1], 1 }))
fn run cb (fn -> view Node, T) = { }
fn main = {
  var w = Wrap { xs = arr 3 Node }
  let _, _ = pair w
  run { if true then { w.xs[0..1], 1 } else { w.xs, 1 } }
}"""),
                ("borrowed_return", """type Node = rec next opt link int
type Wrap = rec xs arr 3 Node
fn pick w ref Wrap -> view Node = { w.xs }
fn pair w ref Wrap -> view Node, int = { return w.xs, 1 }
fn run cb (fn -> view Node, T) = { let _, _ = cb () }
fn main = {
  var w = Wrap { xs = arr 3 Node }
  let _ = pick w
  let _, _ = pair w
  run { select { default => w.xs, 1 } }
}"""),
                ("optional_rebind", """fn pick x ref int, y ref int -> ref int = {
  var r = Some (Some x)
  r = Some (Some y)
  let _ = r
  x
}
fn main = { var n = 1; var m = 2; let _ = pick n m }"""),
                ("caller_tuple", """fn pick x ref int -> ref int = { let y = 0; let r, _ = { x, y }; r }
fn main = { var n = 1; let _ = pick n }"""),
                ("caller_optional", """type Box = rec p opt opt ref int
fn pick x ref int -> ref int = try try (Box { p = Some (Some x) }).p
fn main = { var n = 1; let _ = pick n }"""),
                ("subject_loan", """type Pair = enum Both v view int, b buffer int | Neither
global g arr 2 int
fn make -> arr 2 int = g
fn useview v view int = { let _ = v.len }
fn main = useview (match (Both { (make ())[0..1], buffer int }) {
  Both v b => { let z = v[0..1]; if true then z else b[0..0] }
  Neither => g[0..0]
})"""),
                ("caller_variant", """type Wrap = enum Full y ref int | No
fn pick x ref int -> ref int = match (if true then Full { x } else No) { Full y => y; No => panic "no" }
fn main = { var n = 1; let _ = pick n }"""),
                ("caller_storage", """type Text = rec text str
type TextRef = rec target ref Text
fn borrowtext t ref Text -> str = (TextRef { target = t }).target.text
fn main = { var t = Text { text = "a" }; let _ = borrowtext t }"""),
                ("fresh_initializer", """type Node = rec next opt link int
type Doc = rec child obj Node
persist doc Doc
global item Node = Node { next = None }
fn main = { let _ = item; newobj doc.child (Node { next = None }) }"""),
                ("fresh_return", """type Node = rec next opt link int
fn fresh -> Node = { let n = Node { next = None }; n }
fn main = { let _ = fresh () }"""),
                ("generic_link_target", """fn take x arr 2 opt link T = { }
fn main xs arr arr 2 opt link int = { let n = xs[0]; let _ = n; take xs[0] }"""),
                ("generic_bound_target", """fn take x buffer 2 opt link T = { }
fn main xs arr buffer 2 opt link int = take xs[0]"""),
                ("borrow_part", """type Node = rec next opt link int
fn take x Node = { }
fn borrow x view Node = { }
fn main xs arr Node = { take xs[0]; borrow xs }"""),
                ("borrowed_choice", """type Node = rec next opt link int
type Wrap = rec xs arr Node
type Box = rec item view Node
fn main xs arr Node = {
  let w = Wrap { xs }
  let _ = Box { (if true then w.xs else w.xs[0..1]) }
  var b = buffer view Node
  push b (match 0 { 0 => w.xs[0..1]; _ => w.xs })
}"""),
                ("tuple_address", """type Box T = rec item T
fn main = {
  var n = 1
  let w = Box { Some ({ ref n, 1 }) }
  let _ = Box { w.item }
  let v = w.item
  let _ = Box { v }
}"""),
                ("whole_stores", """type Node = rec next opt link int
type Box = rec item Node
fn main = {
  let n = Node { next = None }
  var b = buffer Node
  push b n
  b[0] = n
  let _ = Box { n }
}"""),
                ("whole_pair", """type Node = rec next opt link int
fn main y Node = { let _, x = { y, Node { next = None } }; let _ = encode x }"""),
                ("whole_try", """type Node = rec next opt link int
fn main = { let y = Some (Node { next = None }); let _ = encode (try y) }"""),
                ("whole_link_choice", "fn main x arr opt link int = { let _ = encode (if true then x else x) }"),
                ("whole_link_array", "fn main x arr opt link int = { let _ = encode x }"),
                ("map_bytes", "type Leaf = rec a " + "arr 1 " * 32 + "byte\n"
                 "fn main m cap Memory = { let _ = map m; let _ = map " + "arr 1 " * 32 + "Leaf m }"),
                ("map_cached", "type Leaf = rec a " + "arr 1 " * 32 + "int\n"
                 "fn main m cap Memory = { let _ = map Leaf m; let _ = map " + "arr 1 " * 32 + "Leaf m }"),
                ("map_plain_record", """type Point = rec x i8, y u64
fn main m cap Memory = { let _ = map arr 2 Point m }"""),
                ("alias_plain", """fn main m cap Memory = { let data = map slice byte m; write data }"""),
                ("alias_fixed", """type Packet = rec id int
type Items = arr 3 arr 2 Packet
type Group = buffer 4 int
fn main = { let _, _ = channel Items 2; let _ = buffer Group }"""),
                ("alias_handles", """type MemoryHandle = cap Memory
type Launch = cap prog0
type Worker = cap prog bool
type Entry = prog bool
fn main = {
  let _, _ = channel MemoryHandle
  let _, _ = channel Launch
  let _, _ = channel Worker
  let _, _ = channel Entry
}"""),
                ("alias_callback", """type Filter = (fn int, bool -> byte)
fn main = { let _, _ = channel Filter }"""),
                ("typed_alias", """type Bytes = slice byte
fn main m cap Memory = { let data = map Bytes m; write data }"""),
                ("build_named", "type Pair = rec a int, b int\nfn main = { let _ = Pair { b = 1 } }"),
                ("build_other", "type Other = rec x int, y int\nfn main = { let _ = Other { y = 1 } }"),
                ("build_first", "type Pair = rec a int, b int\nfn main = { let _ = Pair { a = 1 } }"),
                ("build_left", "type Side = enum Left | Right\nfn main = { let _ = Left }"),
                ("build_right", "type Side = enum Left | Right\nfn main = { let _ = Right }"),
                ("field_first", "type Pair = rec a int, b int\nfn main x Pair = { let _ = x.a }"),
                ("field_second", "type Pair = rec a int, b int\nfn main x Pair = { let _ = x.b }"),
                ("field_renamed", "type Other = rec c int, d int\nfn main x Other = { let _ = x.d }"),
                ("field_positions", """type Left = rec v int, other int
type Right = rec other int, v int
type Third = rec v int, other bool
type Fourth = rec other bool, v int
type Fifth = rec other int, extra int, v int
type Group = rec a Left, b Right, c Third, d Fourth, e Fifth
fn pick x T -> int = x.v
fn main x Group = {
  let _ = pick x.a
  let _ = pick x.b
  let _ = pick x.c
  let _ = pick x.d
  let _ = pick x.e
}"""),
                ("field_length", """type Size = rec len int
fn size x T -> int = x.len
fn main x Size = { let _ = size x; let _ = size "abc" }"""),
                ("named_record", "type Packet = rec n int, ok bool\nfn main x Packet = { }"),
                ("named_rename", "type Other = rec count int, yes bool\nfn main x Other = { }"),
                ("named_change", "type Packet = rec n u32, ok bool\nfn main x Packet = { }"),
                ("named_tag", "type Mode = enum#byte Off#0 | On#3\nfn main x Mode = { }"),
                ("named_payload", "type Mode = enum#byte Off#0 | On#3 v int\nfn main x Mode = { }"),
                ("named_plain", "type Mode = enum Off | On v int\nfn main x Mode = { }"),
                ("named_generic", """type Box T = rec v T
type Pair = rec one Box int, two Box bool
fn save x T = { }
fn main x Pair = save x"""),
                ("packed_comparison", """type Flag = enum#byte Off#0 | On#1
type Bit = packed Flag
type Bits = packed Bit
fn main x Bits = { let _ = x == x; let _ = x != x }"""),
                ("packed_single", """type Flag = enum#byte Off#0 | On#1
type Bit = packed Flag
fn helper y Flag = { }
fn main y Bit = helper y"""),
                ("packed_generic", """type Flag T = enum#byte Off#0 | On#1
type Bit = packed Flag int
type Bits = packed Bit
fn take x Flag T = { }
fn main x Bits = take x"""),
                ("packed_option", """type Flag T = enum#byte Off#0 | On#1
type Bit = packed Flag int
fn take x opt Flag T = { }
fn main x opt Bit = take x"""),
                ("packed_element", """type Flag = enum#byte Off#0 | On#1
type Bit = packed Flag
type Bits = packed Bit
fn helper x arr 1 packed Bits = { }
fn main y arr 1 Bits = helper y"""),
                ("named_packed", """type Mode = enum#byte Off#0 | On#3
type Bit = packed Mode
fn main x packed packed Bit = { }"""),
                ("unused_block_parameter", """fn ignore x T, cb (fn slice T) = { }
fn main = ignore "x" { }"""),
                ("discarded_block_parameter", """fn ignore x T, cb (fn slice T) = { }
fn main = ignore "x" { { it } }"""),
                ("projected_block_parameter", """fn ignore x T, cb (fn slice T) = { }
fn main = ignore "x" { let _ = it.len }"""),
                ("borrow_block_pattern", """fn ignore x T, cb (fn (fn slice T), slice T) = { }
fn main = ignore "x" { f v => f v }"""),
                ("call_block_pattern", """fn ignore x T, cb (fn (fn arr T)) = { }
fn main x arr int = ignore x { it (loop { }) }"""),
                ("borrow_try_coro", """fn take x str = { }
fn ignore x T, cb (fn opt T) = { }
fn main = ignore "x" { let _ = spawn coro take (try it) }"""),
                ("borrow_try_block", """fn ignore x T, cb (fn (fn str), opt T) = { }
fn main = ignore "x" { f v => f (try v) }"""),
                ("discard_try_block", """fn ignore x T, cb (fn opt T) = { }
fn main = ignore "x" { try it; try { it }; try { { it } }; try { let _ = 0; it } }"""),
                ("select_never_optional", """fn ignore x T, cb (fn wchan opt T) = { }
fn main = ignore "x" { select { send it (loop { }) _ => { } } }"""),
                ("send_block_slice", """fn ignore x T, cb (fn wchan slice T) = { }
fn main x arr int = ignore x { try send it (loop { }) }"""),
                ("match_block_parameter", """fn ignore x T, cb (fn opt T) = { }
fn main = ignore "x" { match it { Some y => { let _ = y }; None => { } } }"""),
                ("repeated_program", """type Job = rec n int
fn work x Job = { }
fn run x T = { let _ = prog work }
fn main = { run 1; run true }"""),
                ("named_callback", "type Packet = rec cb (fn int)\nfn main x Packet = { }"),
                ("named_callbacks", """type Message T = enum Idle | Work cb T
fn main x Message (fn byte, int -> bool, u16) = { }"""),
                ("named_global", """type Count = int
type Slot = rec values arr 2 Count
global slot Slot
fn main = { let _ = slot }"""),
                ("named_mutual", """type Request = rec reply wchan Reply
type Reply = rec next rchan Request
fn main x Request = { }"""),
                ("named_recursive", "type Job = rec next wchan Job, id int\nfn main x rchan Job = { }"),
                ("push_count", """type Count = int
fn main n Count = { var xs = buffer int; push xs n }"""),
                ("push_byte", """fn main = {
  var xs = buffer byte
  let x = push xs 255
  x = 1
}"""),
                ("push_ref", """fn append xs ref buffer int = { push xs 1; trim xs }
fn main = { var xs = buffer int; append xs }"""),
                ("push_bound", """fn main = { var xs = buffer 8 bool; push xs true; trim xs }"""),
                ("push_slice", """fn main = { var xs = buffer slice byte; let v = push xs "yes"; write v }"""),
                ("push_block", """fn main = { var xs = buffer int; push xs ({ let n = 1; n }) }"""),
                ("push_generic", """fn insert xs ref buffer T, x T = { push xs x }
fn main = { var xs = buffer int; insert xs 3 }"""),
                ("clone_memory", """fn main m cap Memory = {
  let twin = clone m
  drop twin
  drop m
}"""),
                ("drop_guard", "fn main m opt cap Memory = { if m then drop m }"),
                ("drop_assert", "fn main m opt cap Memory = { assert m; drop m }"),
                ("clone_channels", """fn main = {
  let tx, rx = channel int
  let other = clone tx
  let reader = clone rx
  drop other
  drop reader
  drop tx
  drop rx
}"""),
                ("drop_nested", """fn release x T = drop x
fn main m cap Memory = release (Some m)"""),
                ("drop_limit", "type A = " + "opt " * 32 + "cap Memory\ntype B = " + "opt " * 32
                 + "A\nfn take x B = drop x\nfn main = take None"),
                ("drop_program", "fn main p cap prog0 = drop p"),
                ("lend_memory", "fn main m cap Memory = { let tx, _ = channel cap Memory; try send tx (lend m) }"),
                ("typed_map", """fn main m cap Memory = {
  if let words = map u32 m then words[0] = 1
  let data = map slice byte m
  write data
}"""),
                ("typed_blocks", """fn main = {
  let _ = load u32 ({ "abcd" }) 0
  let _ = load u32 "abcd" ({ let offset = 0; offset })
  let _ = decode bool ({ "x" })
}"""),
                ("typed_load", """fn read bytes str, offset int -> u32 = load u32 bytes offset
fn main = { let _ = read "abcd" 0; let _ = load f32 "abcd" 0 }"""),
                ("typed_decode", """fn main = {
  let _ = decode bool "x"
  let _ = decode arr 2 byte "xx"
}"""),
                ("typed_channel", """fn main = {
  let tx, rx = channel int 2
  try send tx 1
  let _ = try recv rx
}"""),
                ("typed_capacity", """const N int = 1 + 1
fn main = {
  let _, _ = channel byte N
  let _, _ = channel u32
}"""),
                ("typed_generic", """fn read x T, bytes str -> T = load T bytes 0
fn main = { let _ = read 1 "abcdefgh"; let _ = read (byte 1) "b" }"""),
                ("typed_nested", """fn main m cap Memory = {
  if let v = map arr 4 byte m then write v[0]
  let _ = decode opt int "x"
}"""),
                ("print_record_map", """fn main id arr 32 byte = {
  let size, grant = recordgrant id
  let code, data = recordmap (try grant) size
  print code data.len data[0]
}"""),
                ("record_edit", """fn main space cap Space = {
  var dst = arr 8 byte
  let slot = recordstage (recordmount space)
  let _ = recordedit slot 0 "ab"
  let _ = recordeditread slot 0 dst
  let _ = recordadopt slot 1
  let _ = recordwrite slot dst
  let _ = recordread "key" 0 dst[0..2]
  let _ = recordretry slot
}"""),
                ("print_record_hash", """fn main = {
  var state = arr 128 byte
  let n, digest = recordhash "key" 0 1
  let _ = recordhashstep 0 digest n 1 state
  let _ = recordfinish digest
  let _ = recordpublish digest
  let _ = recorddrop digest
  print n digest
}"""),
                ("sys_memory", """fn main m cap Memory = {
  var dst = arr 8 byte
  assert memsize m >= 8
  assert memread m 0 dst
  assert memwrite m 0 dst
  if let bytes = map m then assert bytes.len >= 8
}"""),
                ("sys_bytes", """fn main = {
  var bytes = arr 64 byte
  assert randombytes bytes
  let digest = sha256 bytes
  erasebytes bytes
  write digest
  yield ()
}"""),
                ("sys_create", "fn main = { if let m = memcreate 4096 then assert memsize m == 4096 }"),
                ("sys_encode", """fn save x T -> arr byte = encode x
fn main = { var bytes = arr 8 byte; store bytes 0 (u32 3); write (save true); write (save 1) }"""),
                ("sys_send", "fn main tx wchan byte = { assert send tx 255 }"),
                ("sys_recv", "fn main rx rchan bool = { if let v = recv rx then assert v }"),
                ("system", """fn main = {
  write "hello"
  let hz = cpuHz ()
  let before = cpuTicks ()
  for _ in 0..10 { nop () }
  let _ = nop () == 0
  let _ = (cpuTicks () - before) / hz
  let _ = walltime () - monotime ()
  exit 0
}"""),
                ("time_unit", """type Duration = int
const us Duration = 1000
const ms Duration = 1000us
fn main = { let t = 5ms; let _ = t / 1ms }"""),
                ("bool_logic", "const X bool = !false && 1 + 2 == 3\nfn main = { let _ = X }"),
                ("bool_unit", "const pair int = 2\nconst X bool = 1pair == 2\nfn main = { let _ = X }"),
                ("bool_half", "const HALF float = 0.5\nconst X bool = HALF == 1 / 2\nfn main = { let _ = X }"),
                ("bool_chain", "const Y bool = 1 > 2\nconst X bool = Y || 2.5 < 1.5\nfn main = { let _ = X }"),
                ("bool_true", "const X bool = true\nfn main = { let _ = X }"),
                ("bool_false", "const X bool = false\nfn main = { let _ = X }"),
                ("real_int", "const X f32 = 16777217\nfn main = { let _ = X }"),
                ("real_exact", "const X f32 = 16777217.0\nfn main = { let _ = X }"),
                ("real_narrow", "const X f32 = 16777216.0\nfn main = { let _ = X }"),
                ("real_zero", "const X float = 0.0\nfn main = { let _ = X }"),
                ("real_negative", "const X float = -0.0\nfn main = { let _ = X }"),
                ("real_tie", "const X float = 1.00000000000000011102230246251565404236316680908203125\nfn main = { let _ = X }"),
                ("real_above", "const X float = 1.00000000000000011102230246251565404236316680908203125" + "0" * 768 + "1\nfn main = { let _ = X }"),
                ("real_tiny", "const X float = 0." + "0" * 323 + "5\nfn main = { let _ = X }"),
                ("real_product", """const PI float = 3.141592653589793
const AREA float = -(PI * 4.0 + 1) / 2 % 3.0
fn main = { let _ = AREA }"""),
                ("real_unit", """type Length = float
const cm Length = 0.01
const WIDTH Length = 2.5cm
fn main = { assert WIDTH == 2.5cm }"""),
                ("time_fraction", """type Duration = int
const us Duration = 1000
const sec Duration = 1000000000
fn main = { let t = 0.005sec; let _ = t / 1000us }"""),
                ("unit_int", "const pair int = 2\nfn main = { let _ = 3pair }"),
                ("unit_plain", "fn main = { let _ = 6 }"),
                ("unit_unsigned", "const pair u32 = 2\nfn main = { let _ = 3pair }"),
                ("unit_dependency", """const ONE int = 1
const step int = ONE + 1
const DELTA int = -3step
fn main = { let _ = DELTA + 1step }"""),
                ("unit_negative", """const minus i8 = -2
const low int = -9223372036854775808
fn take v T = { }
fn main = { take 64minus; take 1low; take (-1low) }"""),
                ("clock", """fn elapsed t MonoTime -> Duration = monotime () - t
fn main = { let _ = elapsed (monotime ()) }"""),
                ("clock_only", "fn main = { let _ = monotime () - monotime () }"),
                ("clock_draft", "fn draft = { let _ = spawn coro monotime }\n"
                 "fn main = { let _ = monotime (); let _ = sourceof draft }"),
                ("print_tick", "fn main = { print (cpuTicks ()) (walltime ()) (nop ()) }"),
                ("system_shadow", """fn cpuHz -> bool = true
fn main = { let _ = cpuHz () }"""),
                ("loop_blank", "fn main = { for _ in 0..3 { } }"),
                ("runtime", runtime),
                ("runtime_edit", runtime),
                ("literal_arms", """type Count = int
fn pick x Count -> int = if true then x else 0
fn reverse x Count -> int = if true then 0 else x
fn braced x Count -> int = if true then { 0 } else x
fn main x Count = {
  let _ = pick x
  let _ = reverse x
  let _ = braced x
  let _ = (if true then 1 else 2) == x
}"""),
                ("nested_option", """fn main x opt byte = {
  if (if true then x else 1) then return
  if (if true then 1 else x) then return
}"""),
                ("rooted_option", "fn main x opt cap Memory = { if x then return }"),
                ("writable_index", "fn main = { let x = arr 1 opt cap Memory; assert x[0..1][0] }"),
                ("rooted_index", "fn main x arr 1 opt cap Memory = { if x[0] then return }"),
                ("rooted_field", """type Item = rec value opt cap Memory
fn main x Item = { if x.value then return }"""),
                ("field_never", """type Box = rec value int
fn main x bool = { let _ = Box { value = if x then return else return } }"""),
                ("generic_never", """type Pair A = rec a A, b A
fn main x bool = { let _ = Pair { if x then return else return, 1 } }"""),
                ("index_never", "fn main x bool = { var dst = arr 1 int; dst[if x then { return } else { return }] = 0 }"),
                ("range_never", "fn main x bool = { for _ in 0..(if x then { return } else { return }) { } }"),
                ("narrow", """fn take v T = { }
fn main x opt int = {
  if x then { take x; let _ = x == 1 }
  take x
}"""),
                ("option_local_narrow", "fn main = { let it = Some 1; assert it; let _ = Some ({ it + 1 }) }"),
                ("option_full_blocks", "fn f -> opt opt int = {\n" + "  let _ = 0\n" * 4095
                 + "  Some ({ Some ({ 1 }) })\n}\nfn main = { let _ = f () }"),
                ("option_inner_blank", "fn f -> opt opt int = {\n" + "  let _ = 0\n" * 4094
                 + "  Some ({ Some ({ let _ = 0; 1 }) })\n}\nfn main = { let _ = f () }"),
                ("option_inner_guard", "fn f -> opt opt int = {\n" + "  let _ = 0\n" * 4094
                 + "  Some ({ Some ({ if let _ = Some 1 then 0 else 1 }) })\n}\nfn main = { let _ = f () }"),
                ("option_inner_named", "fn f -> opt opt int = {\n" + "  let _ = 0\n" * 4094
                 + "  Some ({ Some ({ let y = 1; y }) })\n}\nfn main = { let _ = f () }"),
                ("option_inner_payload", "fn f -> opt opt int = {\n" + "  let _ = 0\n" * 4094
                 + "  Some ({ Some ({ if let y = Some 1 then y else 1 }) })\n}\nfn main = { let _ = f () }"),
                ("option_block_narrow", """fn f it opt int -> opt int = { assert it; Some ({ it }) }
fn main = { let _ = f 1 }"""),
                ("option_block", """fn f -> opt int = Some ({ let y = 1; y })
fn main = { let _ = f () }"""),
                ("convert_block", "fn main = { let _ = int ({ let y = 1; y }) }"),
                ("option_block_write", """fn f x int -> opt int = Some ({ var y = x; let z = 2; y = y + z; y })
fn main = { let _ = f 1 }"""),
                ("option_jump", """fn take x opt int = { }
fn main = take (Some (loop { }))"""),
                ("option_later", """fn take x opt T, y T = { }
fn main = take (Some (loop { })) true"""),
                ("option_some", """fn take x T = { }
fn main = { take (Some true); take (Some 4) }"""),
                ("option_none", """fn choose x bool -> opt byte = if x then Some 255 else None
fn main x bool = { if let y = choose x then assert y == 255 }"""),
                ("option_scope", """fn take x T = { }
fn main x opt int = {
  if let value = x then take value else take x
  let value = 0
  take value
}"""),
                ("option_nested", """fn maybe x bool -> opt opt byte = if x then Some None else Some (Some 1)
fn main x bool = { if let y = maybe x then { if let z = y then assert z == 1 } }"""),
                ("option_reverse", """fn pick x opt int, n u32 -> u32 = if let _ = x then 0 else n
fn main = { let _ = pick None 2 }"""),
                ("many_names", """fn take x T = { }
fn main = { var a, _, c = { 1, true, "str" }; a = a + 1; take a; take c }"""),
                ("many_argument", """fn pair -> int, bool = 1, true
fn take x T = { }
fn main = take (pair ())"""),
                ("many_nested", """fn pair -> int, byte = 1, 2
fn take x T = { }
fn main = { let a, b = { pair (), 2 }; let x, y = a; take x; take y; take b }"""),
                ("many_join", """fn optional -> opt int, bool = 1, true
fn plain -> int, bool = 1, false
fn box x T -> T, int = x, 0
fn main c bool = { let _, _ = if c then box (box (optional ())) else box (box (plain ())) }"""),
                ("many_generic", """fn swap x A, y B -> B, A = y, x
fn take x T = { }
fn main x byte = { let a, b = swap x true; take a; take b }"""),
                ("many_return", """fn parts x bool -> byte, opt int = {
  if x then return 255, 1
  0, 2
}
fn main = { let a, b = parts true; assert a == 255; assert b }"""),
                ("many_concrete", """type Flag = bool
fn fail -> Flag, T = { panic "stop" }
fn pair -> bool, int = fail ()
fn main = { let _, _ = pair () }"""),
                ("many_context", """fn fail -> T, bool = { panic "stop" }
fn pair -> byte, bool = fail ()
fn main = { let a, b = pair (); assert b; let _ = a }"""),
                ("many_branch", """fn pair x bool -> i16, float = if x then { 1, 2.5 } else { -1, 0 }
fn main = { let a, b = pair true; let _ = a; let _ = b }"""),
                ("quiet_tuple", "fn consume x opt T, y T = { let _ = y }\nfn main = { "
                 + quiet + "let z = if true then a16 else b16; consume z true }"),
                ("print_draft", "fn draft = { " + quiet + "let z = if true then a16 else b16; "
                 "if let y = z then print y }\nfn main = { let _ = sourceof draft }"),
                ("print_draft_forward", "fn consume x opt T, y T = print y\nfn draft = { " + quiet +
                 "let z = if true then a16 else b16; consume z true }\nfn main = { let _ = sourceof draft }"),
                ("many_unused", """fn pair -> int, byte = 1, 2
fn main = pair ()"""),
                ("convert_digits", """fn take x T = { }
fn main y float = {
  take (int (y * 1000000))
  take (int 1.25)
  take (byte 255)
  take (u64 0xffffffffffffffff)
  take (f32 (-1.5))
}"""),
                ("convert_arms", """fn main x int = {
  let _ = i16 (if x < 0 then 40000 else x)
  let _ = byte (match x { 0 => 1000; _ => x })
}"""),
                ("convert_result", """fn make -> T = { panic "missing" }
fn main = { let _ = u16 (make ()) }"""),
                ("convert_optional", """fn take x opt f32 = { }
fn negative -> opt f32 = -1.5
fn main = { take (-1.5); take (negative ()) }"""),
                ("convert_tag", """type Kind = enum#byte A#0 | B#1
fn take x T = { }
fn main x Kind = take (byte x)"""),
                ("match_enum", """type Event = enum Stop | Idle | Data n byte, flag bool
fn read x Event -> byte = match x { Stop | Idle => 0; Data n flag => if flag then n else 1 }
fn main x Event = { let _ = read x }"""),
                ("match_enum_generic", """type Value A = enum Num x A | Missing
fn get x Value T, fallback T -> T = match x { Num n => n; Missing => fallback }
fn main a Value byte = { let _ = get a 0; assert get (Num { true }) true }"""),
                ("match_enum_packed", """type Item A = enum Pair x A, y A | End
type Packet = rec item packed Item int
fn read p ref Packet -> int = match p.item { Pair a b => a + b; _ => 0 }
fn main = { var x = Packet { Pair { 3, 4 } }; let _ = read x }"""),
                ("match_enum_ref", """type Status = enum#byte Idle#5 | Done#0
fn check x ref Status = match x { Idle => { }; Done => { } }
fn main x Status = { var y = x; check y }"""),
                ("match_enum_many", "type Status = enum " + " | ".join(f"V{i}" for i in range(256))
                 + "\nfn main x Status = { match x { V0 | V64 | V255 => return; _ => { } } }"),
                ("match_option", """fn get x opt T, fallback T -> T = match x { None => fallback; Some v => v }
fn main = { assert get (Some true) false; let _ = get (Some 1) 2 }"""),
                ("match_default", "fn main x opt bool = { match x { Some yes => assert yes; _ => { } } }"),
                ("match_option_literal", """fn read x opt byte -> byte = match x { None => 0; Some n => n }
fn main = { let _ = read None }"""),
                ("match_option_blank", """fn read x opt bool, b byte -> byte = match x { Some _ => 255; None => b }
fn main = { let _ = read None 0 }"""),
                ("match_option_nested", """fn main x opt opt int = {
  match x { Some v => match v { Some n => assert n != 0; None => return }; None => { } }
  let v = 42
  assert v == 42
}"""),
                ("match_digits", """fn digit d u64 -> byte = match d { 0 => 48; 1 | 2 => 49; _ => 57 }
fn main x u64 = { let _ = digit x }"""),
                ("match_literal", """const TWO u32 = 2
fn take x T = { }
fn main x u32 = { take (match x { 1 => 0; TWO => x; _ => 1 }) }"""),
                ("match_never", "fn main x int = { let _ = match x { 0 => return; _ => x } }"),
                ("match_nested", "fn main x int = { match x { 1 => match x { 1 => { }; _ => { } }; 2 => { }; _ => { } } }"),
                ("match_scope", "fn main x int = { match x { 0 => assert x == 0; _ => { } } }"),
                ("channel_limit", "type Box = rec tx wchan arr 16 cap Memory\nfn main x Box = { }"),
                ("channel_option", "type Box = rec rx rchan opt cap Memory\nfn main x Box = { }"),
                ("channel_held", "type Msg = rec s str\ntype Box = rec rx rchan Msg\nfn main x Box = { }"),
                ("layout_limit", "type Big = rec xs arr 4294967295 byte\nfn main x Big = { }"),
                ("layout_tail", "type Tail = rec start int, rest buffer byte\nglobal x Tail\nfn main = { let _ = x.start }"),
                ("layout_link", "type Node = rec next link Node\nfn main x Node = { }"),
                ("scrub_alias", """type Text = str
type OK = bool
scrub fn wipe x Text -> OK = true
fn main = { let _ = wipe "x" }"""),
                ("scrub_call", """scrub fn wipe x ref T -> bool = true
scrub fn relay dst view byte -> bool = wipe (ref dst[0])
fn main = { var dst = arr 1 byte; assert relay dst }"""),
                ("global_coro", """fn work -> int = { yield (); 1 }
fn launch -> task int = spawn coro work
global bg task int = launch ()
fn main = { let _ = await bg }"""),
                ("global_default", """global init int = select { until 0 => 1; default => 2 }
fn main = { let _ = init }"""),
                ("global_inactive", """fn ignore f (fn -> int) -> int = 1
global init int = ignore { yield (); 2 }
fn main = { let _ = init }"""),
                ("start_task", "fn work = { }\nfn main = { let _ = spawn coro work }"),
                ("start_cell", "fn work = { }\nfn main = { let _ = spawn cell work }"),
                ("start_name", 'persist doc int\nfn work = { let _ = doc }\nfn main = { let _ = spawn cell work "worker-1" }'),
                ("start_generic", """fn identity x T -> T = x
fn run x T -> task T = spawn coro identity x
fn main = { let _ = run 1; let _ = run true }"""),
                ("start_cycle", "fn main = { let _ = spawn cell main }"),
                ("select_recv", """fn main rx rchan byte = { let _ = select { recv rx v => try v; default => 0 } }"""),
                ("select_send", """fn main tx wchan byte = { let _ = select { send tx 255 ok => ok; default => false } }"""),
                ("select_payload", """fn main rx rchan int = {
  let _ = select { recv rx a => a; until 0 => return }
}"""),
                ("select_ordered", """fn main = { let tx, rx = channel byte; let n = select { send tx 1 ok => if ok then 1 else 0; recv rx value => int (try value); default => 2 }; assert n == 1 }"""),
                ("select_cell", """fn watch c opt cell -> int = select { await c v => try v; default => 0 }
fn main = { let _ = watch None }"""),
                ("select_places", "fn main = {\n" + "  let _ = buffer int\n" * 63 +
                 "  let _ = select { default => { let a = buffer int; a.len }; until 0 => { let b = buffer int; b.len } }\n}"),
                ("select_until", """fn main = { select { until 0 => { }; default => { } } }"""),
                ("select_alias", """type Inbox = opt rchan int
fn main x Inbox = select { recv x _ => { }; default => { } }"""),
                ("select_deadline", """type Deadline = opt int
fn main x Deadline = select { until x => { }; default => { } }"""),
                ("select_optional", """fn choose rx opt rchan bool -> bool = select { recv rx value => try value; default => false }
fn main = { let _ = choose None }"""),
                ("select_nested", """fn main rx rchan bool = { let result = select { recv rx n => select { recv rx m => try m && try n; default => false }; default => true }; assert result }"""),
                ("select_generic", """fn choose rx rchan T, fallback T -> T = select { recv rx v => try v; default => fallback }
fn main = { let _, r = channel byte; let _ = choose r 1 }"""),
                ("await_task", "fn work = { }\nfn main = { let a = spawn coro work; assert await a }"),
                ("await_result", """fn work x T -> T = x
fn main = { let a = spawn coro work 42; assert try await a == 42 }"""),
                ("await_cell", """fn work = { }
fn main = { let c = try spawn cell work; assert try await c == 0 }"""),
                ("await_many", """fn nop = { }
fn work -> int = 3
fn main = {
  let a = spawn coro nop
  let b = spawn coro work
  let ok, n = await a, b
  assert ok
  assert try n == 3
}"""),
                ("await_lent", """fn main m cap Memory = {
  let tx, _ = channel cap Memory
  try send tx (lend m)
  await m
}"""),
                ("start_draft", """type Item = rec a int
fn work x Item = { }
fn draft = {
  let _ = spawn cell work "worker" { }
  let _ = spawn cell work "worker" { a = 1 }
}
fn main = { let _ = sourceof draft }"""),
                ("start_bound", """persist doc int in shared
fn work x byte = { assert doc == int x }
fn main = { let _ = spawn cell work "worker" 1 in shared }"""),
                ("object_fields", """type Slot = rec child obj int
type Doc = rec slots arr 2 Slot
persist doc Doc
fn main = {
  newobj doc.slots[0].child 42
  moveobj doc.slots[0].child doc.slots[1].child
  let handle = try openobj doc.slots[1].child
  let value = objref handle
  assert (copy value) == 42
  commit doc
}"""),
                ("object_link", """type Slot = rec child obj int
type Doc = rec slot Slot, links buffer 2 link Slot
persist doc Doc
fn main = { if doc.links.len > 0 then { let _ = openobj (ref doc.links[0]).child } }"""),
                ("object_option", """type Doc = rec child obj opt byte
persist doc Doc
fn main = { newobj doc.child 255; commit doc }"""),
                ("commit_pair", "persist x int\npersist y int\nfn main = { x = y; commit x y }"),
                ("commit_reverse", "persist x int\npersist y int\nfn main = { x = y; commit y x }"),
                ("commit_branch", "persist x int in shared\nfn main ready bool = { if ready then commit x }"),
                ("commit_object", "persist state obj int\nfn main = commit state"),
                ("commit_nested", """type Doc = rec part obj int
persist state Doc
persist ordinary int
fn main = { commit ordinary state }"""),
                ("persist_local", "persist first int\nfn main = { first = first + 1 }"),
                ("persist_shared", "persist first int in shared\nfn main = { first = first + 1 }"),
                ("persist_other", "persist first int in other\nfn main = { first = first + 1 }"),
                ("persist_field", "type Doc = rec title str\npersist doc Doc\nfn main = { let _ = doc }"),
                ("persist_rename", "type Page = rec title str\npersist doc Page\nfn main = { let _ = doc }"),
                ("persist_change", "type Doc = rec name str\npersist doc Doc\nfn main = { let _ = doc }"),
                ("persist_cycle", """persist saved int
fn read -> int = first + saved
global first int = read ()
fn main = { let _ = first }"""),
                ("persist_names", "".join(f"persist v{i} int in space{i % 31}\n" for i in range(32))
                 + "fn main = { " + "; ".join(f"let _ = v{i}" for i in range(32)) + " }"),
                ("persist_boot", """type Job = rec data int
type State = rec launch prog Job
persist doc State
fn save x State = { doc = x }
fn main = save doc"""),
                ("global_write", """const PAGE int = 4
global data arr PAGE byte
global used int
fn append c byte = { data[used] = c; used = used + 1 }
fn main = { for c in "hi" { append c }; write data[0..used] }"""),
                ("write_field", """type Item = rec n byte, items arr 2 int, len int
fn set x ref Item = { x.n = 255; x.items[1] = 2; x.len = x.items.len }
fn main x Item = { var y = x; set y; y.n = 0 }"""),
                ("write_view", """type Item = rec count int
fn set xs view Item = { xs[0].count = 1 }
fn main = { var xs = arr 1 Item; set xs; xs[0..1][0].count = 2 }"""),
                ("write_positions", """type First = rec value int, other int
type Last = rec other int, value int
fn store x ref T = { x.value = 7 }
fn main = { var x = First { }; var y = Last { }; store x; store y }"""),
                ("write_nested", """type Page = rec data arr 2 arr 3 byte
global pages arr 2 Page
fn main = { pages[0].data[1][2] = 42 }"""),
                ("write_mapped", """type Data = rec memory cap Memory, cells view byte in memory
fn data -> ref Data = loop { }
fn main = { (data ()).cells[0] = 1 }"""),
                ("block_from", """fn invoke f (fn) = f ()
fn escape -> int = { invoke { invoke { return 2 from escape } }; 1 }
fn main = { let _ = escape () }"""),
                ("block_bind", """fn invoke f (fn -> T) -> T = f ()
fn main = { let _ = invoke { return 1 } }"""),
                ("block_it", """fn invoke f (fn int -> int) -> int = f 3
fn main = { let _ = invoke { it + 1 } }"""),
                ("block_word", """fn invoke f (fn int -> int) -> int = f 3
fn main = { let _ = invoke { n => n + 1 } }"""),
                ("block_names", """fn invoke f (fn T, T -> int), x T -> int = f x x
fn main = { let _ = invoke { a b => a + b } 4 }"""),
                ("block_unused_it", """fn invoke f (fn int) = f 3
fn main = invoke { }"""),
                ("block_capture", """fn invoke f (fn -> int) -> int = f ()
fn main = { let x = 1; let _ = invoke { x + 2 }; let _ = invoke { x + 3 } }"""),
                ("block_nested", """fn invoke f (fn -> int) -> int = f ()
fn wrapped f (fn -> int) -> int = invoke { f () }
fn main = { let _ = wrapped { 1 }; let _ = wrapped { 2 } }"""),
                ("block_return", """fn invoke f (fn -> int) -> int = f ()
fn main = { let _ = invoke { return 123 } }"""),
                ("block_first", """fn invoke f (fn -> T), x T -> T = f ()
fn main = { let _ = invoke { 1 } (byte 2) }"""),
                ("block_pair", """fn invoke a (fn), b (fn) = { a (); b () }
fn main = { var x = 0; invoke { x = 2 } { x = x + 3 } }"""),
                ("global_zero", "global first int = 0\nfn main = { first = first + 1 }"),
                ("global_one", "global first int = 1\nfn main = { first = first + 1 }"),
                ("global_call", """fn identity x T -> T = x
global first int = identity 1
global other bool = identity true
fn main = { let _ = first; let _ = other }"""),
                ("global_record", """type Pair = rec x int, y int
global point Pair = Pair { y = 3 }
fn main = { let _ = point.y }"""),
                ("global_cycle", """fn read -> int = first
global first int = read ()
fn main = { let _ = first }"""),
                ("global_effect", """global earlier int
global later int = { earlier = 2; earlier }
fn main = { let _ = later }"""),
                ("global_name", "global first int\nfn main = { first = first + 1 }"),
                ("global_other", "global second int\nfn main = { second = second + 1 }"),
                ("global_named", "type Count = int\nglobal first Count\nfn main = { first = first + 1 }"),
                ("global_ref", """global value byte
fn set dst ref byte = { dst = 1 }
fn main = set value"""),
                ("each_byte", """fn put c byte = { }
fn main = { for c in "hello" { put c } }"""),
                ("each_buffer", """fn take v T = { }
fn each xs ref arr 3 u16 = { for n in xs { take n } }
fn main = {
  var xs = arr 3 u16
  each xs
  for n in xs[0..2] { take n }
  let ys = buffer bool
  for y in ys { take y }
}"""),
                ("each_recv", "fn main rx rchan int = { for n in rx { let _ = n } }"),
                ("each_var", "fn main rx rchan int = { for var n in rx { let _ = n } }"),
                ("each_write", "fn main rx rchan int = { for var n in rx { n = n + 1; let _ = n } }"),
                ("each_deprecated", """type Bag = rec old arr 4 byte deprecated
fn main x Bag = { for c in { x.old[0..2] } { let _ = c } }"""),
                ("guards", """fn main = {
  if cpuHz () == 0 then panic "no counter"
  for _ in 0..3 { assert nop () == 0 }
}"""),
                ("assert_nested", """fn take v T = { }
fn main x opt opt int = {
  assert x
  if true then { assert x; take x; let _ = x + 1 }
  take x
}"""),
                ("assert_store", """fn edit dst opt view byte = { assert dst; dst[0] = 1 }
fn write_if dst opt view byte = { if dst then dst[0] = 2 }
fn write r opt ref int = { if r then r = 1 }
fn nested r opt opt ref int = { assert r; assert r; r = 2 }
fn main = { var buf = arr 1 byte; edit buf; write_if buf; var n = 0; write n; nested n }"""),
                ("assert_field", """type Info = rec x opt int, y opt int
fn take v T = { }
fn main info Info = { assert info.x; take info.x; take info.y }"""),
                ("panic_arm", """fn take v T = { }
fn main x u32 = { let s = arr 3 byte; take (if x == 0 then panic s else x) }"""),
                ("field_option", """type Info = rec x opt int, y opt int
fn take v T = { }
fn main info Info = { if info.x then { take info.x; take info.y }; take info.x }"""),
                ("mutable_option", """fn take v T = { }
fn main x opt int = { var y = x; if y then take y }"""),
                ("borrow_never", """fn take x ref int = { }
fn nested x opt opt ref int = { }
fn main x bool = {
  if x then take (if x then return else return)
  nested (if x then return else return)
}"""),
                ("assign_never", "fn main x bool = { var a = arr 1 int; a[0] = if x then return else return }"),
                ("logical_never", """fn yes a bool -> bool = a
fn choose x bool -> bool = x && (if x then return true else return false)
fn other x bool -> bool = (if x then return false else return true) || x
fn arg x bool -> bool = yes (if x then return true else return false)
fn main x bool = { let _ = choose x; let _ = other x; let _ = arg x }"""),
                ("sign", "fn main x i8 = { let _ = x == -(-(-128)) }"),
                ("not", "fn main x bool = { let _ = !x && true }"),
                ("return_any", """fn widen x cap Memory -> cap Any = { return x }
fn main x cap Memory = { let _ = widen x }"""),
                ("tag_only", """type State = enum#byte A#0 | B#1
fn main x State = { let _ = x == x; let _ = x != x }"""),
                ("branch_loan", """fn take m view int = { }
fn main = { let b = arr 2 int; take (if true then b else b) }"""),
                ("branch_scope", "fn main x bool = { if x then let _ = 0; let y = true; if y then return }"),
                ("branch_else", "fn main x bool = { if x then { } else let _ = 0; let y = true; if y then return }"),
                ("branch_never", """fn choose x bool -> int = { return if x then return 1 else return 2 }
fn main x bool = { let _ = choose x }"""),
                ("branch_option", """fn choose x opt int -> opt int = if true then x else 1
fn main x opt int = { let _ = choose x }"""),
                ("branch_bool", """type Flag = bool
fn both x Flag -> bool = x && true
fn main x Flag = { let _ = both x }"""),
                ("branch_float", """fn low x f32 -> bool = x < -1
fn main x f32 = { let _ = low x }"""),
                ("branches", """fn save x T = { }
fn main x byte = { save (if 1 < x then 0 else x); save (if x == 1 then -1 else 0) }"""),
                ("optional_tuple_binding", "fn take x T = { }\nfn pair -> int, bool = 1, true\n"
                 "fn main = take (Some (pair ()))"),
                ("range_binding", "fn take x T = { }\nfn main = take (0..1)"),
                ("source_scope", "fn draft = {\n" + "  let _ = 0\n" * 4096 + "}\nfn main = { let _ = sourceof draft }"),
                ("scope_limit", "fn main x int = {\n" + "  let _ = 0\n" * 4093 + "  for _ in 0..x { }\n}"),
                ("store_cap", "fn main x cap Memory = { var dst = arr 1 opt cap Any; dst[0] = x }"),
                ("store_opt_cap", "fn main x opt cap Memory = { var dst = arr 1 opt cap Any; dst[0] = x }"),
                ("store_send", "fn main x wchan int = { var dst = arr 1 opt cap Channel; dst[0] = x }"),
                ("store_receive", "fn main x rchan int = { var dst = arr 1 opt cap Any; dst[0] = x }"),
                ("loop_scope", """fn main data arr 2 int = {
  var dst = data
  for i in 0..dst.len { for j in 0..i { dst[j] = i } }
  let i = 1
  dst[i] = 0
}"""),
                ("source_a", """-- first
fn draft = { }
fn main = { let _ = sourceof draft }"""),
                ("source_b", """-- second
fn draft = { }
fn main = { let _ = sourceof draft }"""),
                ("local_a", "fn main x int = { let a = x; let _ = a }"),
                ("local_b", "fn main y int = { let b = y; let _ = b }"),
                ("packed_field", """type Mode = enum#byte Idle#0 | Busy#1
type Box = rec state packed Mode, other Mode
fn main = Box { other = (Box { state = Idle }).state }"""),
                ("cap_field", """type Box = rec h opt cap Any
fn main m cap Memory = { let _ = Box { h = m } }"""),
                ("named_back", """type Node = rec key int
type Back = opt link Node
type Row = rec prev Back
fn save x T = { }
fn main = { let xs = arr 1 Back; save xs[0]; let row = Row { }; save row.prev }"""),
                ("assign_slice", """type Bag = rec old arr 4 byte deprecated
fn main b Bag = { var dst = arr 1 slice byte; dst[0] = b.old[0..2] }"""),
                ("slice_context", """type Bag = rec old arr 4 byte deprecated
type Shown T = rec s slice T
fn main b Bag = { let x = Shown { s = { b.old[0..2] } }; let _ = x.s.len }"""),
                ("measure_old", """type Bag = rec old arr 4 byte deprecated
fn main b Bag = { let _ = { let _ = 1; { b.old[0..2] } }.len }"""),
                ("slice_old", """type Bag = rec old arr 4 byte deprecated
fn inspect b slice Bag = { let _ = b[0].old[0..2] }
fn main = { let xs = arr 1 Bag; inspect xs }"""),
                ("read_old", """type Bag = rec old arr 4 byte deprecated
fn read v slice byte = { }
fn borrow v slice T = { }
fn main b Bag = { read b.old[0..2]; borrow b.old[0..2] }"""),
                ("context", """fn second x T, y T -> T = y
fn identity x T -> T = x
fn main x u32 = { let a = second x 1; let _ = identity a; let _ = identity x; let _ = identity true }"""),
                ("forward", """fn save x = { }
fn wrap x T = save x
fn main = { wrap true; wrap 1; wrap false }"""),
                ("record", """type Pair A B = rec a A, b B
fn first p Pair A B -> A = p.a
fn use_value x T = { }
fn main p Pair bool int = use_value (first p)"""),
                ("array", """fn inner data arr 3 T = { }
fn outer x T = inner x
fn main x arr 3 byte = outer x"""),
                ("slice", """fn borrow xs slice T = { }
fn main data arr 3 byte = borrow data"""),
                ("packed_tag", """type State = enum#byte A#0 | B#1
type Pair = rec x State, y packed State
fn save x T = { }
fn main p Pair = { save p.x; save p.y }"""),
                ("number_again", """type Count = int
fn take a T, b T = { }
fn main x Count = take 1 x"""),
                ("named_literal", """type Maybe = opt byte
fn take x Maybe = { }
fn main = take 1"""),
                ("borrow_ref", """fn borrow xs slice T = { }
fn edit xs view T = { }
fn relay xs ref arr 3 byte = { borrow xs; edit xs }
fn main data arr 3 byte = { var xs = data; relay xs }"""),
                ("result_hint", """fn zero -> T = 0
fn take x byte = { }
fn main = take (zero ())"""),
                ("nested_optional", """type Maybe = opt int
fn take x opt opt T = { }
fn main x opt Maybe = take x"""),
                ("deprecated_read", """type User = rec age int deprecated
fn take x int = { }
fn main u User = take u.age"""),
                ("view_place", """fn take x ref T = { }
fn relay xs view byte = take xs
fn main xs arr 3 byte = relay xs"""),
                ("borrow_one", """fn choose a opt view int, b opt view int -> opt view int = { if true then return a; b }
fn relay x opt view int, y opt view int -> opt view int = choose x None
fn take x opt view int -> opt view int = { var a = arr 2 int; relay x a }
fn main = { var a = arr 2 int; let _ = take a }"""),
                ("borrow_absent", """fn choose a opt view int, b opt view int -> opt view int = if true then a else b
fn relay x opt view int, y opt view int -> opt view int = if true then x else choose None None
fn take x opt view int -> opt view int = { var a = arr 2 int; relay x a }
fn main = { var a = arr 2 int; let _ = take a }"""),
                ("borrow_literal_cursor", """fn id s str -> str = s
fn relay p str -> str = { var a = arr 2 byte; var v = id a; v = if true then id "xyz" else id a; let _ = v.len; p }
fn main = { let _ = relay "ok" }"""),
                ("borrow_cursor", """fn id s view int -> view int = s
fn relay p view int -> view int = { var a = arr 2 int; var v = id a; v = a[0..1]; v = id a; let _ = v.len; p }
fn main = { var a = arr 2 int; let _ = relay a }"""),
                ("borrow_retarget", """fn choose a str, b str -> str = a
fn relay x str -> str = { var s = x; s = choose x "b"; s }
fn main = { let _ = relay "a" }"""),
                ("borrow_persistent_order", """global g arr 2 int
persist h arr 2 int
fn pick -> view int = { if true then return g[0..0]; h[0..0] }
fn main = { var x = pick (); x = g[0..0]; let _ = x.len }"""),
                ("borrow_literal_first", """global g arr 2 byte
fn pick -> str = if true then "abc" else g[0..2]
fn relay x str, y str -> str = if true then x else pick ()
fn take x str -> str = { var a = arr 2 byte; relay x a }
fn main = { let _ = take "x" }"""),
                ("trim_places", """type Chunk = rec data buffer 8 int
type Outer = rec inner Chunk
global chunks arr 2 Chunk
global bins arr 2 buffer 4 int
fn page i int -> ref Chunk = ref chunks[i]
fn main = {
  var other = buffer 4 int
  let v = other[0..0]
  var a = Outer { }
  trim a.inner.data
  trim chunks[0].data
  let p = page 1
  trim p.data
  let bin = ref bins[1]
  trim bin
  push bin 1
  var base = a.inner.data
  trim base
  var label = base
  label = base
  assert v.len == 0 && label.len == 0 && bin[0] == 1
}"""),
                ("borrow_other_field", """type Pair = rec a buffer 8 int, b buffer 8 int
fn reset p ref Pair = { trim p.a }
fn main = {
  var r = Pair { }
  let v = r.b[0..0]
  reset r
  assert v.len == 0
}"""),
                ("borrow_separate_global", """global g arr 2 int
fn relay x view int, y view int -> view int = { if true then return x; g[0..2] }
fn take x view int -> view int = { var a = arr 2 int; relay x a }
fn main = { var b = arr 2 int; let _ = take b }"""),
                ("borrow_static", """fn id a str -> str = a
fn relay x str, y str -> str = id (if true then x else id "abc")
fn take x str -> str = { var a = arr 2 byte; relay x a }
fn main = { var a = arr 2 byte; let _ = take a }"""),
                ("borrow_separate", """fn relay x view byte, y view byte -> opt view byte, str = { if true then return None, "abc"; x, x }
fn take x view byte -> opt view byte = { var a = arr 2 byte; let v, _ = relay x a; v }
fn main = { var b = arr 2 byte; let _ = take b }"""),
                ("borrow_readonly", """fn literal -> str = "abc"
fn relay x view byte, y view byte -> str = if true then literal () else x
fn take x view byte -> str = { var a = arr 2 byte; relay x a }
fn main = { var b = arr 2 byte; let _ = take b }"""),
                ("borrow_slices", """fn pick p opt view byte -> str = { if let z = p then return z; "abc" }
fn relay x slice int, y slice int -> slice int, str = x, pick None
fn take x slice int -> slice int = { var a = arr 2 int; let v, _ = relay x a; v }
fn main = { var b = arr 2 int; let _ = take b }"""),
                ("borrow_source", """fn second p view int, q view int -> view int = q
fn forward p view int -> view int = {
  var a = arr 2 int
  second a (second a p)
}
fn main = { var b = arr 2 int; let v = forward b; v[0] = 1 }"""),
                ("nested_borrow", """fn take x opt opt ref T = { }
fn edit x opt opt ref int = { }
fn relay p opt opt ref int -> opt opt ref int = p
fn forward p opt opt ref int -> opt opt ref int = relay p
fn pair p opt opt ref int -> opt opt ref int, int = p, 1
fn replace p opt opt ref cap Memory = { assert p; assert p; p = try memcreate 4096 }
fn main = {
  var y = 1
  take y
  edit y
  let p, _ = pair (forward y)
  edit p
  var m = try memcreate 4096
  replace m
  let v = try map m
  store v 0 (u32 1)
}"""),
                ("block_projection", """type Item = rec x arr 3 byte
type Bag = rec old Item deprecated
fn fill x view byte = { }
fn main b Bag = fill ({ b.old }).x"""),
                ("named_optional", """type Maybe = opt int
fn take x opt T = { }
fn main x Maybe = take x"""),
                ("reference", """fn take x ref T = { }
fn write x ref int = { }
fn maybe x opt ref T = { }
fn main x int = { var y = x; take y; write y; maybe y }"""),
                ("reference_field", """type Box = rec x int
fn take x ref T = { }
fn borrow val ref Box = take val.x
fn main x Box = { var y = x; borrow y }"""),
                ("capability", """fn take x cap Any = { }
fn main x cap Memory = take x"""),
                ("channel_capability", """fn take x cap Channel = { }
fn main x wchan int = take x"""),
                ("optional_capability", """fn take x opt cap Any = { }
fn main x opt cap Memory = take x"""),
                ("optional", """fn maybe value opt T = { }
fn main a int = { maybe a; maybe true }"""),
                ("nominal", """type Point = rec x int
type Size = rec x int
type View = rec position Point, size Size
fn save x T = { }
fn main view View = { save view.position; save view.size }"""),
                ("return_option", """fn wrap x T -> opt T = x
fn main = { let _ = wrap 1 }"""),
                ("discard_int", """fn id x T -> T = x
fn main = id 1"""),
                ("float_hint", """fn take x T, y T = { }
fn main x f32 = take x 1"""),
                ("named_hint", """type Count = u32
fn take x T, y T = { }
fn main x Count = take x 1"""),
                ("option_hint", """fn take x T, y opt T = { }
fn main x u32 = take x 1"""),
                ("construct", """type Pair A B = rec a A, b B
fn save x T = { }
fn main x byte = {
  save (Pair { x, true })
  save (Pair { b = true, a = 1 })
  save (Pair { a = x, b = true })
}"""),
                ("field_hint", """type Pair A = rec a A, b A
fn save x T = { }
fn main x u32 = { save (Pair { x, 1 }); save (Pair { b = x, a = 2 }) }"""),
                ("empty", """type Box A = rec value A
fn take x Box u32 = { }
fn main = { take (Box { 1 }); take (Box { }); take { value = 2 } }"""),
                ("optional_record", """type Box A = rec value A
type Maybe = opt Box byte
fn take x Maybe = { }
fn main = take (Box { })"""),
                ("return_record", """type Box A = rec value A
fn wrap x T -> Box T = Box { value = x }
fn save x T = { }
fn main x byte = { save (wrap x); save (wrap 1).value }"""),
                ("variant", """type Result A B = enum Ok value A | Err reason B
fn save x T = { }
fn take x Result u32 bool = save x
fn main = { take (Ok { 1 }); take (Err { reason = true }) }"""),
                ("no_payload", """type Value A = enum Num x A | Missing
fn take x Value byte = { }
fn main = { take (Num { 255 }); take Missing; take (Missing { }) }"""),
                ("packed_hint", """type Value A = enum Num x A | Missing
type Packet = rec field packed Value byte
fn save x T = { }
fn main = save (Packet { field = Num { 255 } })"""),
                ("high_field", "type Many A = rec " + ", ".join(f"f{i} A" for i in range(256))
                 + "\nfn save x T = { }\nfn main = save (Many { f255 = true, f0 = false })"),
                ("wide_zero", """type Id = enum#u64 Big#0x100000000 | Empty#0
type Box = rec id Id
fn main = Box { }"""),
                ("selected_hint", """type Count = u16
type Data = rec n Count
type Pair A = rec a A, b A
fn fresh x int -> Data = Data { }
fn save x T = { }
fn main = { save (Pair { a = (fresh 1).n }); save (Pair { (fresh 1).n, 2 }) }"""),
                ("defaults", """type Count = u16
type Value = enum#u32 First#1 | Empty#0
type Inner = rec tag Value, n Count
type Outer A = rec old int deprecated, a A, b A, inner arr 2 Inner
fn save x T = { }
fn main = save (Outer { a = true })"""),
                ("count_literal", """const N int = 3
fn main = { let _ = arr N byte }"""),
                ("count_folded", """const A int = 1
const N int = A + 2
fn main = { let _ = arr N byte }"""),
                ("count_unit", """const triple int = 3
const N int = 1triple
fn main = { let _ = arr N byte }"""),
                ("count_named", """type Count = u32
const N Count = 3
fn main = { let _ = arr N byte }"""),
                ("count_unsigned", """const N u32 = 3
fn main = { let _ = arr N byte }"""),
                ("count_changed", """const N int = 4
fn main = { let _ = arr N byte }"""),
                ("built", """const N int = 3
fn save x T = { }
fn main = { save (arr N int); save (buffer 4 byte); save (buffer int); save (arr 2 arr 3 byte) }"""),
                ("applications", """type Pair A B = rec a A, b B
fn save x T = { }
fn main = { save (arr 3 (Pair int (opt bool))); save (buffer (Pair bool int)) }"""),
                ("nested", """fn save x T = { }
fn main = { let xs = arr 3 opt bool; save xs[0]; save xs.len }"""),
                ("readonly", """fn save x T = { }
fn inspect xs slice arr 4 byte = save xs[0][1..3]
fn main = { let rows = arr 2 arr 4 byte; inspect rows[0..2] }"""),
                ("names", """type Pos = int
type Row = arr 4 Pos
fn save x T = { }
fn consume a slice T = { }
fn main r Row = { consume r; save r[0]; save r.len; save r[0..r[0]].len }"""),
                ("point_index", """type Tick = int
type Beat = point Tick
fn take x T, y T = { }
fn save x T = { }
fn main b Beat = { take b 1; save "abc"[b] }"""),
                ("named_index", """type Pos = int
fn save x T = { }
fn main i Pos = save "abc"[i]"""),
                ("nested_storage", """fn main = {
  let _ = arr 2 arr 3 byte
  let _ = buffer opt byte
  let _ = buffer 4 int
}"""),
                ("second_letter", """fn make x Z, y A = { let _ = arr 2 A }
fn main = { make 1 1; make false 1 }"""),
                ("generic_buffer", """fn save x T = { }
fn make x T = save (buffer T)
fn main = { make true; make 1 }"""),
                ("positions", """fn save x T = { }
fn index x T -> int = 0
fn main a arr 3 byte = { save a[index true]; save a.len; save a[0..2].len }"""),
                ("bytes", """fn save x T = { }
fn main = { save "g"; save "hi"[0]; save "abc"[0..2][0..1] }"""),
                ("subranges", """fn borrow x slice T = { }
fn change x view T = { }
fn main a arr 4 u32 = { change a[1..3]; borrow a[1..3][0..1] }"""),
                ("selected_index", """type Item = rec flags arr 2 bool
fn save x T = { }
fn main data arr 3 Item = { save data[0].flags[1]; save data[0].flags.len }"""),
                ("print_concrete", 'fn main = print "literal"'),
                ("print_edited", 'fn main = print "literal"'),
                ("print_sparse", 'fn main = print "literal"'),
                ("print_sparse_edit", 'fn main = print "literal"'),
                ("print_text", """const NAME str = "abc"
fn main = { print "a" "b"; print NAME "c" }"""),
                ("print_values", """fn show x T = print "v=" x
fn main data arr 4 byte = { show 1; show true; show data; show data[1] }"""),
                ("print_blob", """const NAME str = blob "54fYw8DMqkmLPUnQJDFWVdVVHTcdmhk1Myu81Kh6cn6K"
fn main = print NAME"""),
                ("blob_data", """type Data = str
const BODY Data = blob "54fYw8DMqkmLPUnQJDFWVdVVHTcdmhk1Myu81Kh6cn6K"
global length int = BODY.len
fn main = { assert length == BODY.len; let _ = BODY[0] }"""),
                ("blob_changed", """type Data = str
const BODY Data = blob "2ETuiwvua3swKgv5od7jTL1q4nsZQdNhk7CgfwhY9vZ5"
global length int = BODY.len
fn main = { assert length == BODY.len; let _ = BODY[0] }"""),
                ("print_constant", """type Label = str
const NAME Label = "abc"
fn save x T = { }
fn main = { save NAME; save "abc"; print NAME }"""),
                ("print_mixed", """type Sample = rec enabled bool, level float
fn main x Sample = { print x.level x.enabled; print x.level }"""),
                ("print_forward", """fn show x T = print x
fn relay x T = show x[0]
fn main = { relay (arr 2 byte); relay (arr 2 bool); relay (arr 3 int) }"""),
                ("print_named", """type Pos = int
type Row = arr 4 Pos
fn show x T = print x
fn main r Row = { show r[0]; show r.len }"""),
                ("print_buffer", """fn show x T = print (buffer T)
fn main n byte = show n"""),
                ("print_read", """type Bag = rec old arr 4 byte deprecated
fn take xs slice T = { }
fn main b Bag = {
  print b.old[0..2]
  print { b.old[0..2] }
  print (if true then { b.old[0..2] } else { b.old[0..2] })
  take (if true then b.old[0..2] else b.old[0..2])
}"""),
                ("print_never", "fn main x bool = print (if x then return else return)"),
                ("callback_box", deep + invoke + "type Box T = rec v T\nfn take b Box bool = { }\nfn main x Queue = take Box { invoke { loop { } } }"),
                ("callback_box_byte", deep + invoke + "type Box T = rec a T, b T\nfn take v U, b Box U = { }\nfn main x Queue = take (byte 1) Box { 1, invoke { loop { } } }"),
                ("callback_box_infer", deep + invoke + "type Box T = rec a T, b T\nfn take b Box U = { }\nfn main x Queue = take Box { true, invoke { loop { } } }"),
                ("callback_box_block", deep + invoke + "type Box T = rec v T\nfn take b Box bool = { }\nfn main x Queue = take Box { { invoke { loop { } } } }"),
                ("callback_box_arm", deep + invoke + "type Box T = rec v T\nfn take b Box U = { }\nfn main x Queue = take Box { if true then true else invoke { loop { } } }"),
                ("callback_box_named", deep + invoke + "type Box T = rec v T\nfn take b Box bool = { }\nfn main x Queue = take (Box { v = invoke { loop { } } })"),
                ("callback_inner_param", deep + invoke + "fn ignore g (fn (fn bool)) = { }\nfn main x Queue = ignore { it (invoke { loop { } }) }"),
                ("callback_until", deep + "fn invoke f (fn -> T) -> opt T = { let v = f (); print v; Some v }\nfn main x Queue = select { until (invoke { loop { } }) => { }; default => { } }"),
                ("callback_nested_result", deep + invoke + "fn take f (fn -> T) = { }\nfn main x Queue = take { if true then { 1, { 2, true } } else { 1, { 2, invoke { loop { } } } } }"),
                ("callback_box_item", deep + "fn invoke f (fn -> T) -> T = { let v = f (); print v.flag; v }\ntype Item T = rec flag T\ntype Box T = rec a T, b T\nfn take b Box (Item U) = { }\nfn main x Queue = take Box { Item { true }, invoke { loop { } } }"),
                ("callback_item_result", deep + "fn invoke f (fn -> T) -> T = { let v = f (); print v.flag; v }\ntype Item = rec flag bool\nfn take f (fn -> T) = { }\nfn main x Queue = take { if true then { 1, Item { true } } else { 1, invoke { loop { } } } }"),
                ("callback_item_element", deep + "fn invoke f (fn -> T) -> T = { let v = f (); print v.flag; v }\ntype Item = rec flag bool\nfn take f (fn -> T) = { }\nfn main x Queue = take { 1, if true then Item { true } else invoke { loop { } } }"),
                ("callback_generic_tuple", deep + invoke + "fn pair -> int, bool = 1, true\nfn take a T, f (fn -> T) = { }\nfn main x Queue = take (pair ()) { 1, invoke { loop { } } }"),
                ("callback_cast_literal", deep + invoke + "fn main x Queue = { let _ = byte (if true then { if true then 1 + 2 else 3 } else invoke { loop { } }) }"),
                ("callback_received", deep + invoke + 'fn main x Queue = { let _, rx = channel cap prog bool; let p = try recv rx; let _ = spawn prog p "worker" (invoke { loop { } }) }'),
                ("start_callback", deep + invoke + "fn work v bool = { }\nfn main x Queue = { let _ = spawn prog work (invoke { loop { } }) }"),
                ("callback_builtin_len", deep + "fn invoke f (fn -> T) -> T = { let v = f (); print v.len; loop { } }\nfn main x Queue = write (invoke { loop { } })"),
                ("callback_qualified", deep + "fn invoke f (fn -> T) -> T = { let v = f (); print v; loop { } }\nfn main x Queue = { var buf = arr 8 byte; std.blit buf (invoke { loop { } }) }"),
                ("callback_cell_name", deep + invoke + 'persist doc int\nfn work x bool = { let _ = doc }\nfn main x Queue = { let _ = spawn cell work "worker" (invoke { loop { } }) }'),
                ("callback_cast_arm", deep + invoke + "fn main x Queue = { let _ = byte (if true then int 1 else invoke { loop { } }) }"),
                ("callback_nested_tuple", deep + invoke + "fn main x Queue = { let _, _ = if true then { 1, { 2, true } } else { 1, { 2, invoke { loop { } } } } }"),
                ("callback_local_input", deep + invoke + "type Use = (fn int, bool)\nfn run f Use = f 1 (invoke { loop { } })\nfn main x Queue = run { _ b => let _ = b }"),
                ("callback_local_generic", deep + invoke + "fn run v T, f (fn T) = { let _ = v; f (invoke { loop { } }) }\nfn main x Queue = run true { let _ = it }"),
                ("callback_expect_pushed", deep + invoke + "fn main x Queue = { var xs = buffer bool; let _ = push xs (invoke { loop { } }) }"),
                ("callback_expect_send", deep + invoke + "fn main x Queue = { let tx, _ = channel bool; try send tx (invoke { loop { } }) }"),
                ("callback_expect_select", deep + invoke + "fn main x Queue = { let tx, _ = channel bool; select { send tx (invoke { loop { } }) ok => { let _ = ok }; default => { } } }"),
                ("callback_expect_index", deep + invoke + "fn main x Queue = { let a = arr 2 bool; let _ = a[invoke { loop { } }] }"),
                ("callback_expect_call", deep + invoke + "fn main x Queue = { let _ = memcreate (invoke { loop { } }) }"),
                ("callback_expect_prior_call", deep + invoke + "fn pair -> int, bool = 1, true\nfn main x Queue = { let _, _ = if true then pair () else { 1, invoke { loop { } } } }"),
                ("callback_expect_prior", deep + invoke + "fn main x Queue = { let _, _ = if true then { 1, true } else { 1, invoke { loop { } } } }"),
                ("callback_expect_some", deep + invoke + "fn main x Queue = { let _ = if true then Some true else Some (invoke { loop { } }) }"),
                ("callback_expect_cast", deep + invoke + "fn main x Queue = { let _ = byte (invoke { loop { } }) }"),
                ("callback_expect_range", deep + invoke + "fn main x Queue = { let a = arr 3 bool; let _ = a[0..(invoke { loop { } })] }"),
                ("callback_expect_explicitret", deep + invoke + "fn take f (fn -> T) = { }\nfn main x Queue = take { if true then return true; return invoke { loop { } } }"),
                ("callback_expect_prioropt", deep + invoke + "fn take a T, b T = { }\nfn main x Queue = take (Some true) (Some (invoke { loop { } }))"),
                ("callback_match_context", deep + invoke + "fn yes -> bool = match 1 { 1 => invoke { loop { } }; _ => true }\nfn main x Queue = { let _ = yes () }"),
                ("callback_global_context", deep + invoke + "global ok bool = invoke { loop { } }\nfn main x Queue = { let _ = ok }"),
                ("callback_tuple_layout", """fn ignore x T, cb (fn -> opt T, int) = { }
fn main = ignore "x" { "x", 1 }"""),
                ("callback_tuple_return", """fn ignore x T, cb (fn -> opt T, int) = { }
fn main = ignore "x" { return "x", 1 }"""),
                ("callback_tuple_context", deep + invoke + "fn yes -> int, bool = 1, invoke { loop { } }\nfn main x Queue = { let _, _ = yes () }"),
                ("callback_logic_context", deep + invoke + "fn main x Queue = { let _ = true && (invoke { loop { } }) }"),
                ("callback_not_context", deep + invoke + "fn main x Queue = { let _ = !(invoke { loop { } }) }"),
                ("callback_some_context", deep + invoke + "fn take x opt bool = { }\nfn main x Queue = take (Some (invoke { loop { } }))"),
                ("callback_if_in_argument", deep + invoke + "fn take x T = { }\nfn main x Queue = take (if true then true else invoke { loop { } })"),
                ("callback_if_in_block", deep + invoke + "fn take f (fn -> T) = { }\nfn main x Queue = take { if true then true else invoke { loop { } } }"),
                ("callback_match_int", deep + invoke + "fn main x Queue = { let _ = match 1 { 0 => loop { }; 1 => 0; _ => invoke { loop { } } } }"),
                ("callback_match_byte", deep + invoke + "fn main x Queue = { let _ = match 1 { 0 => 0; 1 => byte 2; _ => invoke { loop { } } } }"),
                ("callback_select_context", deep + invoke + "fn main x Queue = { let tx, _ = channel int; let _ = select { send tx 1 ok => ok; default => invoke { loop { } } } }"),
                ("callback_tuple_block", deep + invoke + "fn take f (fn -> int, bool) = { let _, _ = f () }\nfn main x Queue = take { 1, invoke { loop { } } }"),
                ("callback_other_arm", deep + invoke + "fn main x Queue = { let _ = if true then true else invoke { loop { } } }"),
                ("callback_prior_array", deep + invoke + "fn take a arr 1 T, b T = { }\nfn main x Queue = take (arr 1 bool) (invoke { loop { } })"),
                ("callback_prior_block", deep + invoke + "fn take a (fn -> T), b (fn -> T) = { }\nfn main x Queue = take { true } { invoke { loop { } } }"),
                ("callback_context_branch", deep + invoke + "fn yes -> bool = if true then invoke { loop { } } else false\nfn main x Queue = { let _ = yes () }"),
                ("callback_context_nested", deep + invoke + "fn take f (fn -> bool) = { let _ = f () }\nfn main x Queue = take { invoke { loop { } } }"),
                ("callback_context_relay", deep + invoke + "fn relay x T -> T = invoke { loop { } }\nfn main x Queue = { let _ = relay true }"),
                ("callback_context_prior", deep + invoke + "fn take a T, b T = { }\nfn main x Queue = take true (invoke { loop { } })"),
                ("callback_object_option", deep + invoke + "type Doc = rec child obj opt bool\npersist doc Doc\nfn main x Queue = newobj doc.child (Some (invoke { loop { } }))"),
                ("callback_object_context", deep + invoke + "type Doc = rec child obj bool\npersist doc Doc\nfn main x Queue = newobj doc.child (invoke { loop { } })"),
                ("callback_context", deep + invoke + "fn usevalue v bool = { }\nfn main x Queue = usevalue (invoke { loop { } })"),
                ("callback_result_context", deep + invoke + "fn yes -> bool = invoke { return true from yes }\nfn main x Queue = { let _ = yes () }"),
                ("callback_field", deep + invoke + "type Pair = rec ok bool\nfn main x Queue = { let _ = Pair { invoke { loop { } } } }"),
                ("callback_assign", deep + invoke + "fn main x Queue = { var ok = true; ok = invoke { loop { } }; assert ok }"),
                ("callback_loop", deep + "fn invoke f (fn -> T) -> T = f ()\nfn main x Queue = print (invoke { loop { return true } })"),
                ("callback_escape", deep + 'fn invoke f (fn -> T) -> T = f ()\nfn main x Queue = print (invoke { if true then return true; panic "no" })'),
                ("callback_element", deep + "fn invoke f (fn -> T) = { let ys = arr 1 T; print ys[0] }\nfn main x Queue = invoke { true }"),
                ("callback_optional", deep + "fn invoke a (fn -> opt T), b (fn -> T) -> T = b ()\nfn main x Queue = print (invoke { Some (loop { }) } { true })"),
                ("callback_exits", deep + "fn invoke f (fn -> opt T) -> T = try f ()\n"
                 "fn main x Queue = print (invoke { " + "if false then return Some (loop { }); " * 45 + "Some true })"),
                ("callback_tail", deep + "fn invoke a (fn -> opt T) -> T = try a ()\nfn main x Queue = print (invoke { if false then return Some (loop { }); Some true })"),
                ("callback_position", deep + "fn invoke a (fn -> opt T, T) -> T = { let _, v = a (); v }\nfn main x Queue = print (invoke { Some (loop { }), true })"),
                ("callback_both", deep + "fn invoke a (fn -> opt T, opt T) -> T = { let _, v = a (); try v }\nfn main x Queue = print (invoke { Some (loop { }), Some true })"),
                ("callback_retry", deep + "fn invoke f (fn -> T), x opt T -> T = f ()\nfn main x Queue = print (invoke { true } (Some (loop { })))"),
                ("callback_before", deep + "fn invoke a (fn -> T), b (fn T) = b (a ())\nfn main x Queue = invoke { true } { print it }"),
                ("callback_byte", deep + "fn invoke f (fn -> T), x T = print (f ())\nfn main x Queue = invoke { 1 } (byte 2)"),
                ("callback_branch", deep + "fn invoke f (fn -> T) -> T = f ()\nfn main x Queue = print (invoke { if true then return true else return false })"),
                ("callback_identity", deep + "fn invoke f (fn T -> T), x T -> T = f x\nfn main x Queue = print (invoke { y => y } true)"),
                ("callback_outer", deep + "fn run f (fn) = f ()\nfn main x Queue = { let it = true; run { print it } }"),
                ("callback_return", deep + "fn invoke f (fn -> T) -> T = f ()\nfn main x Queue = print (invoke { return true })"),
                ("callback_early", deep + "fn invoke f (fn -> T) = print (f ())\nfn main x Queue = invoke { return true }"),
                ("callback_tuple", deep + "fn invoke f (fn -> int, bool) = { let _, x = f (); print x }\nfn main x Queue = invoke { return 1, true }"),
                ("callback_pair", deep + "fn invoke f (fn -> int, T) -> T = { let _, x = f (); x }\nfn main x Queue = print (invoke { 1, true })"),
                ("callback_it", deep + "fn invoke f (fn bool) = f true\nfn main x Queue = invoke { print it }"),
                ("callback_name", deep + "fn invoke f (fn int, bool) = f 1 true\nfn main x Queue = invoke { _ flag => print flag }"),
                ("callback_alias", deep + "type Show = (fn bool)\nfn invoke f Show = f true\nfn main x Queue = invoke { print it }"),
                ("callback_input", deep + "fn invoke f (fn T), y T = f y\nfn main x Queue = invoke { print it } true"),
                ("callback_result", deep + "fn invoke f (fn -> bool) = print (f ())\nfn main x Queue = invoke { true }"),
                ("callback_replay", deep + "fn invoke f (fn -> T) = print (f ())\nfn main x Queue = invoke { true }"),
                ("callback_output", deep + "fn invoke f (fn -> T) -> T = f ()\nfn main x Queue = print (invoke { true })"),
                ("print_forward_letter", "fn main = print true"),
                ("print_cell_draft", 'type Item = rec a int\nfn work x Item = { }\nfn main = print "literal"'),
                ("print_lower_unit", 'fn main = print "literal"'),
                ("print_typed_buffer", "fn main = print true"),
                ("print_phantom", "fn main = print true"),
                ("print_later_binding", "fn main = print true"),
                ("print_empty_buffer", "fn main = print true"),
                ("print_implicit", """fn main = { print true; print false }"""),
                ("print_global_pin", 'fn main = print "hi"'),
                ("print_separate", 'fn child = { }\nfn main = { let _ = prog child; print "hi" }'),
                ("print_selected", 'fn main = print "hi"'),
                ("print_deferred", 'fn main = print "hi"'),
                ("named_child", """fn save x T = { }
fn child x byte = { }
fn helper = save (prog child)
fn main = { helper (); let _ = prog child }"""),
                ("direct_child", """fn child = { }
fn main = { let _ = prog child; child () }"""),
                ("source_only", """fn draft = bad_operation ()
fn bad_operation = { }
fn save x T = { }
type Item = rec n int
fn main = { save (sourceof draft); save (sourceof Item) }"""),
                ("pinned", """const PIN str = "1234567812345678123456781234567812345678123456781234567812345678"
fn save x T = { }
fn helper x T = { save (binary PIN); save x }
fn main = { helper true; helper 1 }"""),
                ("received_cap", """fn save x T = { }
fn main x cap prog byte = save x"""),
                ("received", """fn save x T = { }
fn main x prog byte = save x"""),
                ("hello", None),
                ("shadow", """fn save x T = { }
fn main = { let a = true; { let b = 1; save b }; let b = a; save b }""")):
            if source is not None:
                (tree / "probe.g").write_text(source + "\n")
            if label in ("runtime", "runtime_edit"):
                (tree / "sys/runtime.g").write_text(test.EDITED if label == "runtime_edit" else test.STOCK)
            prelude = tree / "prelude.g"
            if label in ("clock", "clock_only", "clock_draft"):
                prelude.write_text("type Duration = int\ntype MonoTime = point Duration\n")
            elif label == "print_global_pin":
                prelude.write_text('const PIN str = "' + "1" * 64 + '"\n'
                                   'global digest arr 32 byte = binary PIN\n'
                                   'fn printbool x T = { let _ = digest }\n')
            elif label in ("print_selected", "print_separate"):
                prelude.write_text('const PIN str = "' + "1" * 64 + '"\n'
                                   'fn draft = { let _ = binary PIN }\n'
                                   'fn printbool x T = { let _ = prog draft.foo }\n')
            elif label == "print_deferred":
                prelude.write_text("""fn draft = { }
const PIN str = "1234567812345678123456781234567812345678123456781234567812345678"
fn printbool x T = { let _ = prog draft; let _ = binary PIN }
""")
            elif label == "callback_qualified":
                prelude.write_text("fn printbytes x T = { let _ = probe.N0 }\nfn printflush = { }\n")
            elif label in ("callback_until", "callback_builtin_len", "callback_cast_arm", "callback_match_int", "callback_expect_index", "callback_expect_range", "callback_expect_call"):
                prelude.write_text("fn printint x T = { let _ = probe.N0 }\nfn printflush = { }\n")
            elif label in ("callback_byte", "callback_box_byte", "callback_match_byte", "callback_expect_cast", "callback_cast_literal"):
                prelude.write_text("fn printuint x T = { let _ = probe.N0 }\nfn printflush = { }\n")
            elif label.startswith("callback_") or label == "start_callback":
                # Only the selected printer warms N0 before Queue hits the depth limit.
                prelude.write_text("fn printbool x T = { let _ = probe.N0 }\nfn printflush = { }\n")
            elif label == "print_forward_letter":
                prelude.write_text("fn printflush = { }\nfn printbool x T = save x\nfn save x T = { }\n")
            elif label == "print_cell_draft":
                prelude.write_text('fn printflush = { }\nfn printbool x T = { let _ = spawn cell probe.work "worker" { a = 1 } }\n')
            elif label == "print_lower_unit":
                prelude.write_text('fn printbool x T = { let _ = label }\nconst label str = "abc"\n')
            elif label == "print_typed_buffer":
                prelude.write_text("fn printflush = { }\nfn printbool x T = { let _ = identity (buffer T) }\n"
                                   "fn identity x T -> T = x\n")
            elif label == "print_phantom":
                prelude.write_text("type Handle A = rec id u32\nfn printflush = { }\n"
                                   "fn printbool x T = save (buffer (Handle T))\nfn save xs buffer A = { }\n")
            elif label == "print_later_binding":
                prelude.write_text("fn printflush = { }\nfn printbool x T = { let xs = buffer T; save xs[0] true }\n"
                                   "fn save x A, y A = { }\n")
            elif label == "print_empty_buffer":
                prelude.write_text("fn printflush = { }\nfn printbool x T = { let xs = buffer T; let _ = xs[0] }\n")
            elif label in ("print_sparse", "print_sparse_edit"):
                body = "let _ = 1" if label == "print_sparse_edit" else ""
                prelude.write_text(f"fn printbool x T = {{ {body} }}\nfn printint x int = {{ }}\n")
            elif label.startswith("print_"):
                # A concrete printer gets an instance by declaration.
                # Deferred printers expose which calls print actually adds.
                params = (("bool", "bool"), ("int", "int"), ("uint", "u64"),
                          ("float", "float"), ("bytes", "str"))
                concrete = label in ("print_concrete", "print_edited")
                text = "fn printflush = { }\n" + "".join(
                    f"fn print{name} x {ty if concrete else 'T'} = {{ }}\n" for name, ty in params)
                if label == "print_edited":
                    text = text.replace("x bool = { }", "x bool = { let _ = 1 }")
                prelude.write_text(text)
            elif prelude.exists():
                prelude.unlink()
            compare_code = label.startswith(("callback_", "bool_")) or label in ("block_siblings", "block_reuse", "block_local", "block_enclosing", "block_self",
                                     "ignored_block", "named_block", "block_alias", "block_from", "block_bind", "block_it", "block_word", "block_names", "block_unused_it",
                                     "block_capture", "block_nested", "block_return", "block_first", "block_pair",
                                     "erased_limit", "mixed_alias", "forward_alias", "direct_alias",
                                     "source_a", "source_b", "local_a", "local_b", "context", "forward",
                                     "built", "count_literal", "count_folded", "count_changed",
                                     "count_named", "count_unsigned", "count_unit",
                                     "print_text", "print_constant", "print_blob", "blob_data", "blob_changed", "nested", "pinned",
                                     "print_concrete", "print_edited", "print_sparse", "print_sparse_edit", "print_cell_draft",
                                     "print_values", "print_forward", "print_never",
                                     "print_buffer", "print_implicit", "print_named", "print_empty_buffer",
                                     "assign_never", "branch_loan", "nested_storage", "generic_buffer",
                                     "second_letter", "store_cap", "store_opt_cap", "store_send", "store_receive",
                                     "array", "slice", "optional", "return_option", "discard_int",
                                     "float_hint", "subranges", "named_index", "point_index", "named_hint",
                                     "nested_option", "rooted_option", "writable_index", "rooted_index", "range_never",
                                     "many_names", "many_argument", "many_nested", "many_join", "many_generic", "many_return", "many_concrete", "many_context", "many_branch", "many_unused",
                                     "option_local_narrow", "option_full_blocks", "option_inner_blank", "option_inner_guard", "option_inner_named", "option_inner_payload",
                                     "option_block_narrow", "option_block", "convert_block", "option_block_write",
                                     "option_jump", "option_later", "option_some", "option_none", "option_scope", "option_nested", "option_reverse",
                                     "hello", "convert_digits", "convert_arms", "convert_result", "convert_optional",
                                     "match_enum", "match_enum_generic", "match_enum_packed", "match_enum_ref", "match_enum_many",
                                     "match_option", "match_default", "match_option_literal", "match_option_blank", "match_option_nested",
                                     "match_digits", "match_literal", "match_never", "match_nested", "match_scope",
                                     "write_field", "write_view", "write_positions", "write_nested", "write_mapped",
                                     "global_zero", "global_one", "global_call", "global_record", "global_cycle", "global_effect",
                                     "select_recv", "select_send", "select_ordered", "select_cell", "select_places", "select_until",
                                     "select_optional", "select_nested", "select_generic", "select_alias", "select_deadline",
                                     "await_task", "await_result", "await_cell", "await_many", "await_lent",
                                     "start_task", "start_cell", "start_name", "start_generic", "start_cycle", "start_bound", "start_draft",
                                     "commit_pair", "commit_reverse", "commit_branch",
                                     "commit_object", "commit_nested", "object_fields", "object_link", "object_option",
                                     "persist_local", "persist_shared", "persist_other", "persist_field", "persist_rename",
                                     "persist_change", "persist_boot", "persist_cycle", "persist_names",
                                     "global_write", "global_name", "global_other", "global_named", "global_ref",
                                     "each_byte", "each_buffer", "each_recv", "each_var", "each_write",
                                     "literal_arms", "guards", "assert_nested", "assert_store", "panic_arm", "narrow", "mutable_option", "logical_never", "sign", "not",
                                     "runtime", "runtime_edit", "branches", "branch_scope",
                                     "branch_else", "branch_never", "branch_option", "branch_bool", "branch_float",
                                     "real_int", "real_exact", "real_narrow", "real_zero", "real_negative",
                                     "real_tie", "real_above", "real_tiny", "real_product", "real_unit",
                                     "time_unit", "time_fraction", "unit_dependency", "unit_int", "unit_plain", "unit_unsigned", "unit_negative",
                                     "atomic_bytes", "atomic_letter",
                                     "mail_post", "mail_gift", "mail_packet", "mail_offer", "mail_share",
                                     "instance_generic", "instance_open", "instance_start", "instance_tuple", "instance_start0",
                                     "space_io", "cache_io", "replica_owner", "replica_grant", "replica_restrict", "kvts_ops",
                                     "device_frames", "device_input", "device_clipboard", "device_crypto",
                                     "device_split", "device_letter", "device_info", "device_events",
                                     "ref_local", "ref_retarget", "ref_index", "print_ref_view", "ref_select",
                                     "try_value", "try_memory", "try_recv", "copy_ref", "copy_owned", "copy_view",
                                     "typed_alias", "alias_plain", "alias_fixed", "alias_handles", "alias_callback",
                                     "typed_record", "typed_enum", "typed_box", "typed_reused",
                                     "typed_map", "typed_blocks", "typed_load", "typed_decode", "typed_channel", "typed_capacity", "typed_generic", "typed_nested",
                                     "build_named", "build_other", "build_first", "build_left", "build_right",
                                     "construct", "field_hint", "optional_record", "return_record", "variant", "no_payload", "packed_hint", "high_field", "wide_zero",
                                     "field_first", "field_second", "field_renamed", "field_positions", "field_length",
                                     "named_record", "named_rename", "named_change", "named_tag", "named_payload", "named_plain", "named_generic", "named_recursive",
                                     "named_mutual", "named_global", "named_packed", "named_callback", "named_callbacks",
                                     "push_count", "push_byte", "push_ref", "push_bound", "push_slice", "push_block", "push_generic",
                                     "clone_memory", "clone_channels", "drop_guard", "drop_assert", "drop_nested", "drop_limit", "drop_program", "lend_memory",
                                     "print_record_map", "record_edit", "print_record_hash",
                                     "sys_memory", "sys_bytes", "sys_create", "sys_encode", "sys_send", "sys_recv",
                                     "arithmetic", "quantities", "points", "clock", "clock_only", "clock_draft", "system", "system_shadow", "print_tick",
                                     "range_binding", "loop_exit", "loop_never", "assign_local", "assign_ref", "assign_named", "assign_view", "loop_blank", "loop_scope", "positions",
                                     "option_hint", "bytes", "source_only", "received_cap", "received", "shadow")
            flag = "--hashes" if compare_code else "--instances"
            path, entry = ("src", "tests.hello.main") if label == "hello" else (tree, "probe.main")
            output = subprocess.check_output([test.BUILD / "snapshot", path, entry, flag])
            expected, pack = output.split(b"\0", 1)
            if compare_code:
                code, pack = pack[:32], pack[32:]
                assert any(code)
            count = len(expected.splitlines())
            root, data, _, manifest = unpack(pack)
            for name, flags in manifest[2].items():
                if flags & 2:
                    expected += b"P " + name + b"\n"
                if flags & 4:
                    expected += b"B " + name + b" " + manifest[3][name].hex().encode() + b"\n"
            op = 0xfffffffb if compare_code else 0xfffffffc
            actual = test.exchange(peer, struct.pack("<I", op) + root + data, 1 << 20)
            if compare_code:
                value, actual = actual[:32], actual[32:]
                assert value == code, (label, value.hex(), code.hex())
                hashes[label] = value
                rows = expected.splitlines()
                reached = [row for row in rows if not row.endswith(b"\t" + b"0" * 64)]
                if label in ("block_alias", "mixed_alias", "forward_alias", "direct_alias"):
                    saves = [row for row in reached if row.startswith(b"probe.save\tint\t")]
                    assert len(saves) == (2 if label == "direct_alias" else 1)
                if label in ("runtime", "runtime_edit"):
                    runtime_rows[label] = dict(row.split(b"\t") for row in reached)
                if label == "erased_limit":
                    assert count == 129 and len(reached) == 66
                hashed_instances += len(reached)
            assert sorted(actual.splitlines()) == sorted(expected.splitlines()), (label, actual, expected)
            print(label, count, "function instances", "references", len(expected.splitlines()) - count)
    assert hashes["typed_alias"] == hashes["alias_plain"]
    assert hashes["build_named"] == hashes["build_other"] != hashes["build_first"]
    assert hashes["build_left"] != hashes["build_right"]
    assert hashes["field_first"] != hashes["field_second"] == hashes["field_renamed"]
    assert hashes["named_packed"] == hashes["named_tag"]
    assert hashes["named_record"] == hashes["named_rename"] != hashes["named_change"]
    assert len({hashes[key] for key in ("global_name", "persist_local", "persist_shared", "persist_other")}) == 4
    assert len({hashes[key] for key in ("start_task", "start_cell", "start_name")}) == 3
    assert hashes["commit_pair"] != hashes["commit_reverse"]
    assert hashes["persist_field"] == hashes["persist_rename"] != hashes["persist_change"]
    assert len({hashes[key] for key in ("global_name", "global_zero", "global_one")}) == 3
    assert hashes["global_name"] == hashes["global_named"]
    assert hashes["global_name"] != hashes["global_other"]
    assert hashes["each_recv"] != hashes["each_var"]
    assert hashes["real_int"] == hashes["real_exact"] != hashes["real_narrow"]
    assert hashes["real_zero"] != hashes["real_negative"]
    assert hashes["real_tie"] != hashes["real_above"]
    assert hashes["time_unit"] == hashes["time_fraction"]
    assert hashes["unit_int"] == hashes["unit_plain"] != hashes["unit_unsigned"]
    assert hashes["count_named"] == hashes["count_unsigned"] != hashes["count_literal"]
    assert hashes["count_literal"] == hashes["count_unit"] == hashes["count_folded"] != hashes["count_changed"]
    assert hashes["print_concrete"] != hashes["print_edited"]
    assert hashes["blob_data"] != hashes["blob_changed"]
    assert hashes["print_sparse"] == hashes["print_sparse_edit"]
    assert hashes["source_a"] != hashes["source_b"]
    assert hashes["local_a"] == hashes["local_b"]
    before, after = runtime_rows["runtime"], runtime_rows["runtime_edit"]
    assert before.keys() == after.keys() and len(before) == 4
    assert {name for name in before if before[name] != after[name]} == {b"probe.main", b"sys.runtime.memcpy"}
    print(len(hashes), "program code hashes and", hashed_instances, "function hashes")


def check(peer, cases):
    requirements(peer)
    instances(peer)
    bad_bindings(peer)
    namespace_limits(peer)
    for key, name, (root, data, expected, manifest) in cases:
        compare(peer, root, data, name, expected, manifest)
        if key == "cycle":
            sequence = [obj for _, obj in records(data)]
            compare(peer, root, lex.unit(sequence[0], *reversed(sequence[1:])), name, expected, manifest)
            selector = sequence[0][:-4] + struct.pack("<I", 2)
            test.exchange(peer, b"\xff" * 4 + digest(selector) + lex.unit(selector, *sequence[1:]),
                          0, "bad source index")
    assert cases[0][2][0] != cases[1][2][0]
    root, data, _, _ = cases[0][2]
    first = next(records(data))[1]
    for bad, reason in ((data[:2], "truncated"), (data[:-1], "length"),
                        (lex.unit(first), "missing source"), (data + lex.unit(first), "duplicate"),
                        (data + lex.unit(b"\x01extra\n"), "unreachable"),
                        (lex.unit(bytes(1048536)), "length"), (lex.unit(b""), "length")):
        test.exchange(peer, b"\xff" * 4 + root + bad, 0, reason)
    test.exchange(peer, b"\xff" * 4 + bytes(32) + data, 0, "wrong source root")
    for obj, reason in ((b"\x05" + bytes(35), "bad source selector"),
                        (b"\x04\x01\0\0\0x.\0" + bytes(36), "bad source member"),
                        (b"\x04\x01\0\0\0X.y\0" + bytes(36), "bad source member")):
        test.exchange(peer, b"\xff" * 4 + digest(obj) + lex.unit(obj), 0, reason)
    many = lex.unit(*(struct.pack("<I", i) for i in range(16385)))
    large = lex.unit(*(bytes([i]) * 1048535 for i in range(9)))
    for data, reason in ((many, "too many source objects"), (large, "source pack too large")):
        test.exchange(peer, b"\xff" * 4 + root + data, 0, reason)
    for source, error in ((b"fn use use int = use\n", None), (b"fn wrong = 0\n", "wrong stored"),
                          (b"fn use = use  \n", "noncanonical"),
                          (b"fn use = 0\nfn second = 0\n", "expected one"),
                          (b"-- empty\n", "expected one"),
                          (b"fn use = 1\n-- loose\n", "expected one")):
        text = b"\x01" + source
        group = b"\x04" + struct.pack("<I", 1) + b"old.use\0" + digest(text) + bytes(4)
        data = lex.unit(group, text)
        if error:
            test.exchange(peer, b"\xff" * 4 + digest(group) + data, 0, error)
        else:
            compare(peer, digest(group), data, "old.use")
    print("malformed source packs refused")


def programs(directory):
    # Both peers get the same bytes. Keep only the current closure in memory.
    def capture(case):
        tree, name = case.args
        path = directory / name
        with path.open("wb") as out:
            subprocess.run([test.BUILD / "snapshot", tree, name, "--requirements"], stdout=out, check=True)
        return path

    with ThreadPoolExecutor(max_workers=3) as pool:
        return list(pool.map(capture, suite.programs()))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--programs", action="store_true", help="also compare every Garden entry point")
    args = parser.parse_args()
    subprocess.run(["gmake", test.BUILD / "snapshot", test.BUILD / "syntax"], check=True)
    cases = list(fixtures())
    with tempfile.TemporaryDirectory() as tmp:
        paths = programs(Path(tmp)) if args.programs else []

        def run(peer):
            check(peer, cases)
            for path in paths:
                snapshot, _, _ = compare_requirements(peer, path.name, path.read_bytes())
                root, data, expected, manifest = snapshot
                compare(peer, root, data, path.name, expected, manifest)

        lex.main(run, batch=args.programs)
