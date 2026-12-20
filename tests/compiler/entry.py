"""N8.5. Compare source-built entry points with the checked-stream control."""
from pathlib import Path
import struct
import subprocess
import tempfile

import hello
import lex
import linker
import runtime
import snapshot
import source
import test


def inputs(directory):
    target = (directory / "target.bin").read_bytes()
    page = (directory / "linker/runtime.bin").read_bytes()
    sdk = (directory / "guest/sdk").read_bytes()
    return target, sdk, page


def main():
    subprocess.run([*source.MAKE, "guest-input", test.BUILD / "snapshot", test.BUILD / "export"], check=True)
    subprocess.run([*source.MAKE, "TARGET=web", "guest-input"], check=True)
    profiles = [inputs(d) for d in (test.BUILD, linker.WEB)]
    # A later scope reuses the same slots. Carrying all 100 bindings
    # through 90 unrelated loops would exceed the SSA value limit.
    earlier = "".join(f"let a{i} = {i}; let _ = a{i}; " for i in range(100))
    later = "".join(f"var b{i} = 0; b{i} = 1; let _ = b{i}; " for i in range(100))
    loops = "for _ in 0..1 { }; " * 90
    first = "".join(f"var a{i} = 0; let _ = a{i}; " for i in range(100))
    writes = "".join(f"a{i} = 1; " for i in range(100))
    bounds = first + "for _ in 0..1 { }; " * 73 + "for _ in 0..{ " + writes + "1 } { }"
    # A store after a break or continue must not reserve a loop phi.
    interrupted = "".join(f"loop {{ a{i} = if true then break else continue }}; " for i in range(100))
    index = "{ for _ in 0..2 { n = n + 1 }; assert n == 2; 0 }"
    base = '({ n = 0; "a" })'
    prelude = Path("src/prelude.g").read_text()
    long_name = "k" * 64
    cases = {}
    for name, body in [
        # The index runs first. The base loops need no phis for these writes.
        ("indexwrites", "{" + first + 'let _ = ({ ' + loops + ' "a" })[{' + writes + "0 }] }"),
        ("indexloop", f"{{ var n = 0; let _ = {base}[{index}] }}"),
        ("lowloop", f"{{ var n = 0; let _ = {base}[{index}..1] }}"),
        ("highloop", f"{{ var n = 0; let _ = {base}[0..{index}] }}"),
        ("output", r'{ write "direct\n"; let s = "again\n"; write s }'),
        ("constantprint", 'const Word str = "joined"\nfn main = { print Word "!" "\\n" }'),
        ("batch", r'{ nop (); print "batch" "ed"; write "\n"; nop (); assert nop () == 0 }'),
        ("counters", "{ assert cpuHz () > 0; let a = cpuTicks (); assert cpuTicks () >= a }"),
        ("clock", "{ let a = monotime (); assert monotime () >= a }"),
        ("sync", "{ for _ in 0..3 { assert nop () == 0 } }"),
        ("pushed", "{ for _ in 0..2 { for _ in 0..5 { nop (); nop () } } }"),
        ("breaktest", "{ while { break; false } { nop () }; assert true }"),
        ("write_return", "{ write (if true then return else return); assert false }"),
        ("exit_return", "{ exit (loop { return }); assert false }"),
        ("store_return", "global x int\nfn stop = { x = if true then return else return; assert false }\n"
                         "fn main = { x = 7; stop (); assert x == 7 }"),
        ("local_return", "{ var x = 0; x = loop { return }; assert x == 1 }"),
        ("never_stored", "{ " + first + loops + interrupted + "}"),
        ("panic_return", "{ panic (if false then return else return); assert false }"),
        ("print_return", 'fn early -> int = { write "first"; 1 }\nfn late -> int = { assert false; 2 }\n'
                         'fn main = { print (early ()) (if true then return else return) (late ()); assert false }'),
        ("quit", "{ exit 0; assert false }"),
        ("panic", r'{ write "before\n"; panic "probe panic\n" }'),
        ("nopresult", "fn value -> int = { nop (); nop (); nop () }\nfn main = { assert value () == 0 }"),
        ("noplocal", "{ let a = { nop (); nop () }; assert a == 0 }"),
        ("nopdiscard", "{ nop (); nop () }"),
        ("nopnested", '{ { { print "nested"; nop () } } }'),
        ("nopsite", '{ nop (); write "pre"; assert false }'),
        ("mixedprint", r'{ print "int " (-17) " byte " (byte 7) " flag " true " float " (f32 1.25) "\n" }'),
        ("literal_comment", '{ print "ok" }'),
        ("custom_call", "{ printint 42 }"),
        ("custom_literal", '{ print "ok" }'),
        ("ordered", 'fn count -> int = { print "inner " 1 "\\n"; 2 }\nfn main = { print "outer " (count ()) "\\n" }'),
        ("fullprint", '{ print ' + ' '.join(str(i) for i in range(32)) + ' }'),
        ("global_order", "global later int = 0\nglobal early int = { later = 7; later }\n"
                         "fn main = { assert early == 7; assert later == 0 }"),
        ("global_panic", 'global x int = { panic "stopped"; 1 }\nfn main = { assert x == 1 }'),
        ("global_init", "global count int\nfn next -> int = { count = count + 1; count }\n"
                        "global first int = next ()\nglobal second int = next ()\n"
                        "fn main = { assert first == 1 && second == 2 && count == 2 }"),
        ("global_fault", f"global {long_name} int = 1\n"
                         f'global init int = {{ assert {long_name} == 0; panic "later"; 1 }}\n'
                         f"fn main = {{ return; let _ = {long_name}; let _ = init }}"),
        ("sequence_stop", '{ var a = copy "AB"; print a (if true then return else return) }'),
        ("build_arr", Path("lang/test/build_arr.g").read_text()),
        ("array_forward", "fn check b view byte, n int = { assert b.len == n }\n"
                          "fn show x ref arr byte = { check x 2; print x x.len }\n"
                          'fn main = { var a = copy "AB"; show a }'),
        ("array_ref_copy", "fn clone x ref arr int -> arr int = copy x\n"
                           "fn check y arr int = { assert y.len == 1 && y[0] == 7 }\n"
                           "fn test x ref arr int = { var y = copy ref x; y[0] = 42; check (copy x); "
                           "assert x[0] == 7 && y[0] == 42 }\n"
                           "fn main = { var b = buffer int; push b 7; var a = copy b[0..1]; "
                           "test a; let z = clone a; a[0] = 1; assert z[0] == 7 }"),
        ("array_ref_dead", '{ var a = copy "x"; return; let _ = copy { ref a } }'),
        ("array_ref_dead_call", "fn f x ref arr byte = { return; let _ = copy { x } }\n"
                                'fn main = { var a = copy "x"; f a }'),
        ("array_ref_empty", 'fn clone x ref arr byte -> arr byte = copy x\n'
                            'fn main = { var a = copy ""; let b = clone a; assert b.len == 0 }'),
        ("array_ref", "fn set x ref arr int = { x[0] = 42 }\n"
                      "fn relay y ref arr int = set (ref y)\n"
                      "fn main = { var b = buffer int; push b 1; var a = copy b[0..1]; "
                      "relay a; assert a[0] == 42 && b[0] == 1 }"),
        ("sequence_print", '{ var a = copy "AB"; var b = buffer byte; push b 67; print a 1 b a.len }'),
        ("sequence_write", 'fn tail s str -> arr byte = copy s[1..s.len]\n'
                           'fn main = { let t = tail "abcd"; write t }'),
        ("array_print", "{ var a = arr 2 byte; a[0] = 65; a[1] = 66; print 1 a 2 }"),
        ("erase", "{ var a = arr 4 byte; a[0] = 42; a[1] = 7; erasebytes a[1..4]; "
                  "assert a[0] == 42 && a[1] == 0; erasebytes a; assert a[0] == 0 }"),
        ("array_local", "fn set b view byte, x byte = { b[1] = x }\n"
                        "fn main = { var a = arr 3 byte; set a 42; let b = a; set a 7; "
                        "assert b[1] == 42 && a[1] == 7 && b.len == 3 }"),
        ("array_copy", "global data arr 2 int\nfn main = { var a = arr 2 int; a[1] = 42; data = a; "
                       "a = arr 2 int; assert a[1] == 0; a = data; data = arr 2 int; "
                       "assert a[1] == 42 && data[1] == 0 }"),
        ("array_loop", "{ for i in 0..4 { var a = arr 3 int; assert a[0] == 0; a[0] = i } }"),
        ("local_bounds", "{ var a = arr 2 i16; a[a.len] = 0 }"),
        ("array_init", "global a arr 8192 int = arr 8192 int\nfn main = { assert a[8191] == 0 }"),
        ("array_early", "fn f s str, i int -> arr 3 byte = { if i == 0 then return arr 3 byte; "
                        "var a = arr 3 byte; a[i] = s[0]; a }\n"
                        'fn main = { assert (f "a" 1)[1] == 97; assert (f "b" 0)[0] == 0 }'),
        ("array_choice_view", "fn set v view byte = { v[0] = 9 }\n"
                              "fn main = { var a = arr 2 byte; var b = arr 2 byte; let _ = b; "
                              "set (if true then a else b); set ({ a })[0..2]; set ({ if true then a else b })[0..2]; "
                              "assert a[0] == 0; set a; assert a[0] == 9 }"),
        ("array_arg", "fn change before arr 3 byte, dst view byte -> byte = { dst[0] = 9; before[0] }\n"
                      "fn main = { var b = arr 3 byte; b[0] = 7; assert change b b == 7 && b[0] == 9 }"),
        ("array_order", "global data arr 2 int\nfn change -> int = { data[1] = 7; 1 }\n"
                        "fn read x arr 2 int, i int -> int = x[i]\n"
                        "fn main = { data[1] = 42; assert read data (change ()) == 42 && data[1] == 7 }"),
        ("array_last", "fn read i int, x arr 2 int -> int = x[i]\nfn main = { assert read 1 (arr 2 int) == 0 }"),
        ("array_choice", "global a arr 2 int\nglobal b arr 2 int\n"
                         "fn pick choose bool -> arr 2 int = if choose then a else b\n"
                         "fn main = { a[0] = 7; b[0] = 42; let x = pick true; a[0] = 0; "
                         "assert x[0] == 7 && (pick false)[0] == 42 }"),
        ("array_dead", "global g arr 3 int\nfn arr -> arr 3 int = g\nfn main = { return; let _ = arr () }"),
        ("array_return", "fn pair x int -> arr 2 int = { var r = arr 2 int; r[0] = x; r }\n"
                         "fn main = { let a = pair 42; let b = pair 7; assert a[0] == 42 && b[0] == 7 }"),
        ("array_reset", "global later arr 3 byte = { count = count + 1; arr 3 byte }\nglobal count int\n"
                        "global early byte = { later[2] = 7; later[2] }\n"
                        "fn main = { assert early == 7 && later[2] == 0 && count == 1 }"),
        ("array_index", "global a arr 3 int\nglobal b arr 7 byte\n"
                        "fn main = { assert a.len == 3 && a[2] == 0; a[1] = 42; b[2] = byte a[1]; assert b[1..4][1] == 42 }"),
        ("array_borrow", "global a arr 2 byte\nfn use_bytes v view byte, n int = { assert v.len == n }\n"
                         "fn main = { let v = a[0..2]; assert v.len == 2; use_bytes a a.len; use_bytes a v.len; "
                         "use_bytes a 2; use_bytes a (a.len + 0); "
                         "use_bytes a (if true then return else return); assert false }"),
        ("array_view", "global b arr 7 byte\nfn set v view byte = { v[0] = 42 }\n"
                       "fn main = { let v = b[2..5]; set v; assert b[2] == 42 && v.len == 3 }"),
        ("iterate_choice", "{ var a = arr 2 int; a[0] = 1; a[1] = 2; var sum = 0; "
                           "for x in (if true then a else a) { sum = sum + x; a[1] = 9 }; assert sum == 3 && a[1] == 9 }"),
        ("grow_held", "fn verify a view int, b int = { assert a[0] == 42 && b == 12 }\n"
                      "fn main = { var x = arr 1 int; verify (if true then { var a = buffer int; push a 42; "
                      "a[0..1] } else x[0..1]) (if true then { var b = buffer int; push b 12; b[0] } else 0) }"),
        ("grow_iterable", "{ for x in { var z = buffer int; push z 3; var a = buffer int; push a 1; push a 2; a[0..2] } "
                          "{ var b = buffer int; push b 42; push b 43; assert x < 3 } }"),
        ("grow_disjoint", "{ var b = buffer int; var a = buffer int; push a 42; let xs = a[0..1]; "
                          "push b 1; trim b; assert xs[0] == 42 && b.len == 0 }"),
        ("grow_arm", "fn main = if true then let _ = buffer int else let _ = buffer int"),
        ("grow_outer", "{ var a = arr 2 int; var b = arr 2 int; for x in { var z = buffer int; push z 1; "
                       "if true then a[0..2] else b[0..2] } { var y = buffer int; push y 42; assert x == 0 } }"),
        ("grow_length", "{ assert { var a = buffer int; push a 42; a.len } + "
                        "{ var b = buffer int; push b 1; b[0] } == 2 }"),
        ("grow_nested", "{ for x in { var z = buffer int; push z 19; { var a = buffer int; push a 42; "
                        "push a 13; a[0..2] } } { var b = buffer int; push b 1; push b 2; assert x > 12 } }"),
        ("grow_index", "{ assert ({ var a = buffer int; push a 42; a[0..1] })"
                       "[{ var b = buffer int; push b 0; b[0] }] == 42 }"),
        ("grow_init", "fn helper -> int = { var x = buffer int; push x 5; x[0] }\n"
                      "global y int = helper ()\nfn main = { var b = buffer int; push b 1; assert y == 5 && b[0] == 1 }"),
        ("array_from_slice", '{ var a = copy "abcd"; let b = copy a[1..3]; a[1] = 65; '
                             'assert a.len == 4 && b.len == 2 && b[0] == 98; let empty = copy ""; assert empty.len == 0 }'),
        ("array_arm", '{ if true then let _ = copy { var b = copy "xx"; b[0..2] } '
                      'else { let _ = copy { var c = copy "yy"; c[0..2] } } }'),
        ("array_exit", '{ let a = copy "x"[{ return; 0 }..1]; assert a.len == 1 }'),
        ("dead_prefix", "{ return; var x = 7; let _ = ref x }"),
        ("array_clone", "{ var a = buffer i16; push a (-7); var b = copy a[0..1]; let c = b; b[0] = 2; "
                        "for x in c { assert x == -7 }; assert b[0] == 2 && a[0] == -7 }"),
        ("grow_copy", "{ var a = buffer int; push a 1; var b = a; push b 2; assert a.len == 1; "
                      "a = b; b[0] = 7; assert a.len == 2 && a[0] == 1; a = buffer int; assert a.len == 0 }"),
        ("grow_copy_trim", "{ var a = buffer int; push a 42; var b = a; var c = buffer int; c = a; let v = b[0..1]; "
                           "trim a; assert v[0] == 42 && c[0] == 42 && a.len == 0 }"),
        ("grow_rebind", "{ var a = buffer int; push a 3; push a 4; var b = buffer int; push b 7; "
                        "let v = b[0..1]; var n = 0; for x in a { n = n + x; a = b }; "
                        "assert n == 3 && v[0] == 7 && a.len == 1 }"),
        ("grow_replace", "{ var a = buffer byte; push a 7; var b = buffer byte; for _ in 0..3 { b = a; push b 8 }; "
                         "b = b; assert a.len == 1 && b.len == 2 && b[1] == 8 }"),
        ("grow_calls", "fn leaf = { var a = buffer int; push a 3 }\n"
                       "fn mid = { var a = buffer byte; push a 4; leaf (); assert a[0] == 4 }\n"
                       "fn main = { var b = buffer int; push b 2; leaf (); mid (); assert b[0] == 2 }"),
        ("grow_loop", "{ var a = buffer i16; push a (-7); push a 4; var n = 0; "
                      "for x in a { n = n + int x; trim a }; assert n == -7 && a.len == 0 }"),
        ("grow_scope", "{ { var a = buffer int; push a 1 }; var b = buffer int; "
                       "push b ({ push b 2; 3 }); b[0] = 4; let v = b[0..2]; assert v[0] == 4 && v[1] == 3 }"),
        ("counted_order", "{ var a = buffer 2 int; push a ({ push a 1; 2 }); assert a[0] == 1 && a[1] == 2; "
                          "push a ({ trim a; 7 }); assert a.len == 1 && a[0] == 7 }"),
        ("counted_disjoint", "{ var a = buffer 2 int; var b = buffer 2 int; push a 1; push b 2; "
                             "let v = a[0..1]; let n = b[0]; b[0] = 4; trim b; assert v[0] == 1 && b.len == 0 && n == 2 }"),
        ("counted_argument", "{ var a = buffer 2 int; push a 1; let v = a[0..1]; var c = buffer 2 int; "
                             "push c ({ var d = buffer 2 int; var e = a; assert d.len == 0; trim d; "
                             "assert e.len == 1; 3 }); assert v[0] == 1 && c[0] == 3 }"),
        ("argument_slot", "{ var a = buffer 1 int; push a ({ var x = 1; let y = 2; x = x + y; x }); "
                          "assert a[0] == 3 }"),
        ("counted_reuse", "{ { var a = buffer 1 int; push a 3; let v = a[0..1]; assert v[0] == 3 }; "
                          "var a = buffer 1 int; push a 4; trim a; assert a.len == 0 }"),
        ("counted_loop", "{ var a = buffer 2 i16; push a (-7); push a 4; var n = 0; "
                         "for x in a { n = n + int x; trim a }; assert n == -7 }"),
        ("counted_view", "fn set v view int = { v[0] = 9 }\n"
                         "fn main = { var a = buffer 2 int; push a 2; set (if true then a else a); "
                         "set ({ a })[0..1]; assert a[0] == 2; set a; assert a[0] == 9 }"),
        ("counted_value", "{ var a = buffer 2 int; push a 1; push a 2; var sum = 0; "
                          "for x in (if true then a else a) { sum = sum + x; a[1] = 9 }; assert sum == 3 && a[1] == 9 }"),
        ("counted_copy", "fn pair -> buffer 2 byte = { var a = buffer 2 byte; push a 8; a }\n"
                         "fn main = { var b = pair (); let c = b; b[0] = 2; assert c[0] == 8 && b[0] == 2 }"),
        ("counted_return", "{ var a = buffer 3 byte; push a 42; push a (loop { return }); assert false }"),
        ("counted_choice", "{ var a = buffer 3 byte; push a 42; push a (if true then return else return); assert false }"),
        ("counted_final_return", "{ var a = buffer 3 byte; push a 42; push a (loop { return }) }"),
        ("counted_final_choice", "{ var a = buffer 3 byte; push a 42; push a (if true then return else return) }"),
        ("counted_loop_return", "{ var a = buffer 3 byte; push a 42; loop { push a (loop { return }) } }"),
        ("counted_full", "{ var a = buffer 1 int; push a ({ push a 1; 2 }) }"),
        ("iterate_array", "{ var a = arr 3 int; var sum = 0; for x in a { a[2] = 5; sum = sum + x }; assert sum == 5 }"),
        ("iterate_view", "fn sum a view i16 -> int = { var n = 0; for x in a { n = n + int x }; n }\n"
                         "fn main = { var a = arr 4 i16; a[1] = -7; assert sum a[1..3] == -7 }"),
        ("iterate_slice", '{ var a = "abc"; var n = 0; for x in a { n = n + int x; a = "" }; assert n == 97 }'),
        ("iterate_nested", '{ var n = 0; for x in "ab" { for y in "ab" { if x == y then continue; n = n + 1 } }; '
                           'assert n == 2 }'),
        ("scalar_view", "fn put x view i16 = { x[1] = -123 }\nfn read x slice i16 -> i16 = x[1..3][1]\n"
                        "fn main = { var a = arr 5 i16; put a[1..4]; assert read a == -123 }"),
        ("scalar_choice", "fn read x slice i32 -> i32 = x[0]\nfn main = { var a = arr 5 i32; a[1] = -7; "
                          "let t = if a[0] == 0 then a[1..4] else a[0..1]; assert read t == -7 }"),
        ("scalar_bounds", "{ var a = arr 3 u32; a[1..3][2] = 1 }"),
        ("array_store", "global a arr 2 i16\nglobal n int\n"
                        "fn index -> int = { assert n == 1; 1 }\nfn value -> i16 = { n = 1; -7 }\n"
                        "fn main = { a[index ()] = value (); assert a[1] == -7 }"),
        ("array_bounds", "global a arr 3 byte\nfn main = { let i = a.len; a[i] = 1 }"),
        ("global_loop", "global counter int\nfn bump = { counter = counter + 1 }\n"
                        "fn main = { assert counter == 0; for _ in 0..3 { bump () }; assert counter == 3 }"),
        ("global_fields", "global a byte\nglobal b int\nglobal c bool\nglobal d f32\n"
                          "fn main = { c = true; b = 42; a = 255; d = 1.25; assert a == 255 && b == 42 && c && d == 1.25 }"),
        ("chain", "fn f = { }\nfn g = f ()\nfn main = g ()"),
        ("diamond", "fn add x int -> int = x + 1\nfn left x int -> int = add (add x)\n"
                    "fn right x int -> int = add (x * 2)\nfn main = { assert left 3 + right 3 == 12 }"),
        ("cross", "fn a x int -> int = x * 2\nfn b x int -> int = a x + 1\n"
                  "fn c x int -> int = b (a x)\nfn main = { assert a 1 + c 2 + b 0 == 12 }"),
        ("helper", "fn helper = { }\nfn main = helper ()"),
        ("square", "fn square x int -> int = x * x\nfn main = { assert square 7 == 49 }"),
        ("two", "fn sub x int, y int -> int = x - y\nfn test x int -> bool = x == 3\nfn main = { assert test (sub 5 2) }"),
        ("repeated", "fn f x int -> int = { if x < 0 then return -x; x }\nfn main = { assert f (-1) + f 2 == 3 }"),
        ("mixed", "fn f x i8, y u32 -> u64 = u64 (int x + int y)\nfn main = { assert f 3 4 == 7 }"),
        ("discarded_tail", 'fn g = { var a = copy "x"; assert a.len == 1; return; { a } }\nfn main = g ()'),
        ("sequence_length", 'fn f -> arr byte = copy "abc"\n'
                            'fn main = { assert (f ()).len == 3; return; assert (f ()).len == 0 }'),
        ("sequence_replace", "fn make n int -> buffer int = { var b = buffer int; push b n; b }\n"
                             "fn main = { var b = make 1; assert b[0] == 1; b = buffer int; assert b.len == 0 }"),
        ("sequence_project", "fn f n int -> buffer int = { var b = buffer int; push b n; b }\n"
                             "fn check a view int, b view int = { assert a[0] == 1 && b[0] == 2 }\n"
                             "fn main = { assert (f 42)[0] == 42; check (f 1)[0..1] (f 2)[0..1] }"),
        ("sequence_nested", 'fn id a arr byte -> arr byte = a\n'
                            'fn main = { assert (id (copy "abc"))[1] == 98 }'),
        ("sequence_return", "fn twice a arr byte -> arr byte = { var out = buffer byte; "
                            "for b in a { push out b }; for b in a { push out b }; copy out[0..out.len] }\n"
                            'fn main = { let d = twice (copy "abc"); assert d.len == 6 && d[3] == 97 }'),
        ("buffer_return", "fn make n int -> buffer int = { var a = buffer int; push a n; return a }\n"
                          "fn main = { var x = make 41; let y = make 42; push x 1; assert x[0] + x[1] == y[0] }"),
        ("tail_copy", "fn tail s str -> arr byte = copy s[1..s.len]\n"
                         'fn main = { let t = tail "abcd"; assert t.len == 3 && t[0] == 98 }'),
        ("sequence_args", "fn f a arr byte, b buffer byte, c arr byte -> int = int a[0] + b.len + int c[0]\n"
                          'fn main = { assert f (copy "A") (buffer byte) (copy "B") == 131 }'),
        ("sequence_scope", "fn f a arr i32 -> int = int a[0]\n"
                           "fn main = { assert f (copy { var b = buffer i32; push b 42; b[0..1] }) == 42 }"),
        ("dead_copy", "fn f a arr byte, n int = { assert a.len == n }\n"
                      "fn g = { var a = buffer int; push a 42; assert a[0] == 42 }\n"
                      'fn main = { g (); return; f (copy "x") (if true then return else return) }'),
        ("array_params", "fn sum n int, x arr i16, y arr i16 -> int = n + int x[0] + int y[0]\n"
                         "fn main = { var b = buffer i16; push b 3; let a = copy b[0..1]; assert sum 36 a a == 42 }"),
        ("buffer_param", "fn check a buffer int = { var b = a; b[0] = 4; assert b[0] == 4 && a[0] == 3 }\n"
                         "fn pass a buffer int = check a\n"
                         "fn main = { var a = buffer int; push a 3; pass a; assert a[0] == 3 }"),
        ("array_interrupted", "fn f x arr byte, n int = { assert x.len == n }\n"
                              'fn main = { let a = copy "abc"; f a (if true then return else return) }'),
        ("dead_sequence_call", "fn f a arr byte, n int = { assert a.len == n }\n"
                       'fn main = { let a = copy "abc"; assert a.len == 3; return; '
                       'f (if true then a else a) (if true then return else return) }'),
        ("interrupted", "fn f x int, y int, z int = { assert x + y == z }\nfn g -> int = 3\n"
                        "fn main = f 1 (if true then return else return) (g ())"),
        ("callee", "fn helper x int = { let y = x; assert y == 0 }\nfn main = helper 1"),
        ("abandoned", "fn f x int -> int = 1 + { return x; 2 }\nfn main = { assert f 1 == 1 }"),
        ("deadtext", 'fn f = { }\nfn main = { f (); return; let _ = "unused" }'),
        ("deadmatch", "{ return; assert match 1 { 1 => true; _ => false } }"),
        ("deadcall", "fn f x int -> int = x\nfn main = { return; assert match 1 { 1 => f 2 == 2; _ => false } }"),
        ("empty", "{ }"),
        ("early", "{ if true then return }"),
        ("dead", "{ if true then return else return; assert false }"),
        ("operand", "{ assert { return; true } }"),
        ("body", "{ for i in 0..3 { assert i == 0; return; assert false } }"),
        ("range", "{ for i in 0..3 { assert i < 4 } }"),
        ("branch", "{ assert (1 < 2 && 3 > 2) }"),
        ("locals", "{ let x = 1; var y = 0; if x == 1 then { y = 2 } else { y = 3 }; assert y == 2 }"),
        ("reuse", "{ var x = 1; { let y = 2; x = y }; let b = x == 2; assert b }"),
        ("carry", "{ var x = 0; for i in 0..4 { let y = i; x = y }; assert x == 3 }"),
        ("nested", "{ var x = false; for i in 0..2 { for j in 0..2 { if i != j then { x = true } } }; assert x }"),
        ("bounds", "{ " + bounds + " }"),
        ("disjoint", "{ { " + earlier + loops + " }; { " + later + " } }"),
        ("bare", "{ if true then let _ = 1 else return; let x = 2; assert x == 2 }"),
        ("while", "{ var i = 0; while i < 5 { i = i + 1; if i < 4 then continue; break }; assert i == 4 }"),
        ("loop", "{ var n = 0; loop { n = n + 1; if n == 3 then break }; assert n == 3 }"),
        ("nestedexit", "{ var n = 0; for i in 0..4 { if i == 2 then continue; loop { n = n + 1; break } }; assert n == 3 }"),
        ("condition", "{ var x = 0; while { x = x + 1; if x == 2 then break; true } { }; assert x == 2 }"),
        ("breakscope", "{ loop { let _ = 1; break }; if true then let _ = 2 }"),
        ("whilescope", "{ while true { let _ = 1; break }; while false { let _ = true; break } }"),
        ("boundexit", "{ loop { for _ in 0..{ break; 1 } { assert false }; assert false } }"),
        ("text", r'{ let s = "ab\n\t\r\0\"\\"; assert s.len == 8; assert s[5] == 0 }'),
        ("badindex", '{ let x = ""; let _ = x[0] }'),
        ("badspan", '{ let x = "a"; let _ = x[0..2] }'),
        ("emptytext", '{ let s = ""; assert s.len == 0 }'),
        ("textcall", 'fn choose x str, y str, a bool -> str = if a then x else y\n'
                     'fn main = { let s = choose "hi" "abc" false; assert s.len == 3; assert s[2] == 99 }'),
        ("substring", 'fn take x str -> str = { return x[1..3] }\nfn main = { let y = take "abc"; assert y.len == 2 && y[0] == 98 }'),
        ("textconstant", 'const Word str = "ü"\nfn main = { assert Word.len == 2 }'),
        ("textlocal", 'fn main = { var x = "hi"; for _ in 0..2 { x = "abc" }; assert x.len == 3 }'),
        ("constants", "const A int = -7\nconst B int = A * 2\nconst C bool = true\n"
                      "fn read -> int = probe.B\nfn main = { assert C && read () == -14 }"),
        ("limits", "const Min int = -9223372036854775808\nconst Max u64 = 18446744073709551615\n"
                   "fn main = { assert Min < 0; assert Max >> 63 == 1 }"),
        # A named constant folds at binary64 before the use narrows it.
        # The same decimal used directly in "round" rounds up at binary32.
        ("folded", "const X f32 = 1.00000005960464477539062500001\nconst Y float = -0.0\n"
                   "fn main = { assert X == 1.0; assert 1.0 / Y < 0.0 }"),
        ("units", "const scale f32 = 2.5\nfn main = { assert 2scale == 5.0 }"),
        ("real", "fn half x float -> float = -x / 2.0\nfn main = { assert half 1.5 == -0.75 }"),
        ("single", "fn scale x f32 -> f32 = x * 3.0 - 1\nfn main = { assert scale 2.5 == 6.5 }"),
        ("round", "fn above -> f32 = 1.00000005960464477539062500001\n"
                  "fn tie -> f32 = 1.000000059604644775390625\n"
                  "fn main = { assert above () > 1.0; assert tie () == 1.0 }"),
        ("subnormal", "fn tiny -> f32 = 0.000000000000000000000000000000000000000000001\n"
                      "fn main = { assert tiny () > 0.0 }"),
        ("nan", "{ let x = 0.0 / 0.0; let _ = int x }"),
        ("unordered", "{ let z = f32 0.0; let n = z / z; assert n != n && !(n <= z) && !(z >= n) }"),
        ("negativezero", "fn zero -> float = -0.0\nfn main = { assert 1.0 / (zero ()) < 0.0 }"),
        ("convert", "{ let x = f32 3.5; assert int (float x + 1.0) == 4 }"),
        ("signed", "{ let x = i8 7; let y = i16 (-x); assert i32 y == -7 }"),
        ("wide", "{ let x = u64 18446744073709551615; assert x >> 63 == 1 }"),
        ("bits", "{ let x = u16 17; let y = u32 ((x | 2) ^ 1); assert byte ((y << 1) & 255) == 36 }"),
        ("narrow", "{ let x = 128; let _ = i8 x }"),
        ("shift", "{ let x = u16 16; let _ = 1 << x }"),
        ("arithmetic", "{ var x = 0; for i in 0..5 { x = x + i * 2 }; assert (x - 4) / 3 == 5; assert -x % 3 == -2 }"),
        ("overflow", "{ let x = 9223372036854775807; let _ = x + 1 }"),
        ("negate", "{ let x = -9223372036854775808; let _ = -x }"),
        ("zero", "{ let x = 0; let _ = 1 / x }"),
        ("named_bytes", "type Bytes = arr byte\nfn main data Bytes = { assert data.len == 8 }"),
        ("decode_named", 'type Pixel = byte\nfn main = { let _ = try decode Pixel "*"; '
                         'if decode bool "x" then assert false; assert decode byte "*" }'),
        ("decode_scalar", '{ assert try decode byte "*" == 42; assert try decode bool "\\0" == false }'),
        ("fault", "{ assert true; assert false }"),
    ]:
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp)
            if name in ("array_forward", "build_arr", "sequence_stop", "sequence_print", "array_print", "batch", "nopsite", "print_return", "mixedprint", "ordered", "fullprint"):
                (tree / "prelude.g").write_text(prelude)
            if name == "literal_comment":
                (tree / "prelude.g").write_text(prelude.replace("fn printflush =", "-- edited\nfn printflush ="))
            if name in ("custom_call", "custom_literal"):
                (tree / "prelude.g").write_text("fn printint n int = { assert n == 42 }\nfn printflush = { }\n")
            text = body if body.startswith(("-- ", "fn ", "const ", "global ", "type ")) else f"fn main = {body}"
            (tree / "probe.g").write_text(text + "\n")
            root, pack, _, _ = snapshot.freeze(tree, "probe.main")
            checked = tree / "control.in"
            subprocess.run([test.BUILD / "export", "--program", tree, "probe.main", checked], check=True)
            request = struct.pack("<I", 0xfffffff8) + root + lex.unit(pack)
            assert name not in cases, name
            cases[name] = request, checked.read_bytes()

    for name in ("hello", "entropy", "entry_bytes"):
        with tempfile.TemporaryDirectory() as tmp:
            program = f"tests.{name}.main"
            root, pack, _, _ = snapshot.freeze(Path("src"), program)
            checked = Path(tmp) / "control.in"
            subprocess.run([test.BUILD / "export", "--program", "src", program, checked], check=True)
            cases[name] = struct.pack("<I", 0xfffffff8) + root + lex.unit(pack), checked.read_bytes()

    # These outstanding arguments make a long chain exceed the cell
    # stack. Splitting it at an unconditional return drops a relocation
    # but the checked stack budget still includes the call in the tail.
    params = ", ".join(f"x{i} int" for i in range(16))
    args = " ".join(str(i) for i in range(1, 16))
    inner = " ".join(str(i) for i in range(16, 31))
    chain = [f"fn hold {params} -> int = x15", "fn f0 -> int = 1"]
    for i in range(1, 3300):
        call = f"f{i - 1} ()"
        body = f"hold {args} (hold {inner} ({call}))" if i != 1650 else f"{{ return 1; {call} }}"
        chain.append(f"fn f{i} -> int = {body}")
    # A direct call to a function named arr still counts after return.
    chain.extend(["global g arr 3 int", "fn arr -> arr 3 int = { let _ = f3299 (); g }",
                  "fn main = { return; let _ = arr () }"])

    # The C snapshot or checked stream cannot represent these cases.
    # Check the same stored definitions directly, including dead uses.
    # Both block results hold their element places until the assertion ends.
    live = "".join(f"  var p{i} = buffer int\n  push p{i} 3\n" for i in range(63)).encode()
    refusals = []
    for value, main, why in [
        (None, live + b"  assert {\n    var a = buffer int\n    push a 42\n    a[0]\n  } + "
                      b"{\n    var b = buffer int\n    push b 0\n    b[0]\n  } == 42\n", "data stack capacity"),
        (b"x" * 16384, b"  @X\n" * 128 + b"  assert @X[0] == 120\n", None),
        (b"x" * 16384, b"  @X\n" * 256, "literal pool capacity"),
        (b"\\q", b"  return\n  let _ = @X\n", "E010 main:2 "),
        (None, b"  var b = buffer int\n  push b 1\n  let v = b[0..1]\n  b = buffer int\n  assert v[0] == 1\n",
         "unsupported trim with buffer borrow"),
        (None, b"  var a = buffer 2 int\n  return\n  let r = push a 66\n  trim a\n  r = 0\n",
         "unsupported trim with buffer borrow"),
        (None, b"  var a = buffer 2 byte\n  push a 65\n  print (push a 66) {\n    trim a\n    loop { return }\n  }\n",
         "unsupported trim with buffer borrow"),
        (None, b"  var a = buffer 1 int\n  push a 7\n  let v = a[0..1]\n  trim a\n  assert v[0] == 7\n",
         "unsupported trim with buffer borrow"),
        (None, b"  var a = buffer 1 int\n  push a 7\n  for x in a[0..1] {\n    trim a\n    assert x == 7\n  }\n",
         "unsupported trim with buffer borrow"),
        (None, b'  return\n  let _ = "\\q"\n', "E010 main:2 "),
        (None, b'  let _ = "\\q"\n  assert 1\n', "E008 main:2 "),
        (None, b"  print 42\n  return\n", "E007 main:1 "),
        (None, b"  return\n  print ()\n", "E007 main:2 "),
        (None, b"  print true\n  assert 1\n", "E008 main:2 "),
    ]:
        text = b"\x01fn main = {\n" + main + b"}\n"
        one = struct.pack("<I", 1)
        group = b"\x04" + one + b"main\0" + snapshot.digest(text)
        if value is None:
            group += bytes(4)
            pack = lex.unit(group, text)
        else:
            constant = b'\x01const X str = "' + value + b'"\n'
            leaf = b"\x04" + one + b"X\0" + snapshot.digest(constant) + bytes(4)
            group += one + b"X\0" + snapshot.digest(leaf)
            pack = lex.unit(group, text, leaf, constant)
        raw = struct.pack("<I", 0xfffffff8) + snapshot.digest(group) + lex.unit(pack)
        if why is None:
            large = raw
        else:
            refusals.append((raw, why))
    for text, why in [
        ("\n".join(chain), "cell stack capacity"),
        ('fn f x ref arr byte = { let _ = copy { x } }\nfn main = { var a = copy "x"; f a }',
         "expected local array reference"),
        ("fn main x int = { }", "unsupported application entry"),
        ("fn f a buffer str, n int = { assert a.len == n }\n"
         "fn main = f (buffer str) (if true then return else return)", "unsupported temporary element"),
        ("fn id x T -> T = x\nfn main = { let _ = id 1 }", "expected ordinary scalar functions"),
    ]:
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp)
            (tree / "probe.g").write_text(text + "\n")
            root, pack, _, _ = snapshot.freeze(tree, "probe.main")
            if why == "cell stack capacity":
                checked = tree / "control.in"
                subprocess.run([test.BUILD / "export", "--program", tree, "probe.main", checked], check=True)
                deep = checked.read_bytes()
            refusals.append((struct.pack("<I", 0xfffffff8) + root + lex.unit(pack), why))

    # The SDK cannot implement a different revision of the prelude.
    with tempfile.TemporaryDirectory() as tmp:
        tree = Path(tmp)
        (tree / "probe.g").write_text("fn main = { print 42 }\n")
        (tree / "prelude.g").write_text(prelude.replace('fn printint n int = {', 'fn printint n int = { printbyte 43;'))
        root, pack, _, _ = snapshot.freeze(tree, "probe.main")
        refusals.append((struct.pack("<I", 0xfffffff8) + root + lex.unit(pack), "unsupported prelude printer"))

        (tree / "probe.g").write_text("fn main = { print true; return; let _ = printlen }\n")
        (tree / "prelude.g").write_text(prelude)
        root, pack, _, _ = snapshot.freeze(tree, "probe.main")
        refusals.append((struct.pack("<I", 0xfffffff8) + root + lex.unit(pack), "unsupported application global"))

    expected = {}

    # The checked worker shares the caller with the byte entry.
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "worker.in"
        subprocess.run([test.BUILD / "export", "--program", "src", "tests.entry.worker", path], check=True)
        worker_input = path.read_bytes()

    def control(peer):
        target, sdk, page = profiles[0]
        expected["worker", target] = linker.link(peer, target, worker_input, sdk, page)
        for target, sdk, page in profiles:
            linker.link(peer, target, deep, sdk, page, error="cell stack capacity")
        for name, (_, checked) in cases.items():
            for target, sdk, page in profiles:
                expected[name, target] = linker.link(peer, target, checked, sdk, page)

    test.session(control)
    images = {}

    def check(peer):
        for name, (request, _) in cases.items():
            for target, sdk, page in profiles:
                data = request + target + lex.unit(page) + sdk
                actual = test.exchange(peer, data, linker.PROGRAM_MAX)
                assert actual == expected[name, target], (name, target)
                images[name, target] = actual
        # The final literal starts beyond the 2 MiB instruction buffer.
        # Compare scanners directly and execute the load on each profile.
        for target, sdk, page in profiles:
            data = large + target + lex.unit(page) + sdk
            actual = test.exchange(peer, data, linker.PROGRAM_MAX)
            first = images.setdefault(("large", target), actual)
            assert len(actual) > 2**21 and actual == first
        for raw, error in refusals:
            for target, sdk, page in profiles:
                test.exchange(peer, raw + target + lex.unit(page) + sdk, 0, error)
        test.exchange(peer, request[:-1], 0, "short source pack")
        test.exchange(peer, request + target, 0, "invalid application support")
        print(len(images), "complete application images matched")

    lex.main(check)
    # Byte entry points require a first message. Bind the native
    # scanner's image under its checked identity in the entry suite.
    with tempfile.TemporaryDirectory(dir=runtime.NATIVE) as tmp:
        home = Path(tmp).relative_to(Path.cwd())
        caller = Path("_build/tests/entry.g.bin")
        child = home / "bytes.bin"
        child.write_bytes(images["entry_bytes", profiles[0][0]])
        worker = home / "worker.bin"
        worker.write_bytes(expected["worker", profiles[0][0]])
        choice = subprocess.check_output(["python3", "tools/selection.py", "0", caller,
                                          "--bind", f"tests.entry.worker={worker}", "--fixture", worker,
                                          "--bind", f"tests.entry_bytes.main={child}", "--fixture", child], text=True)
        log = subprocess.check_output(["./run.sh", "incognito=1", choice.strip(), caller],
                                      text=True, stderr=subprocess.STDOUT, timeout=90)
        assert "entry: three workers and empty entry passed" in log and ": fault:" not in log, log[-1800:]
        assert "cell 0: exit 0:" in log, log[-1800:]
        del cases["entry_bytes"], cases["named_bytes"]
        print("byte entry passed")
    with tempfile.TemporaryDirectory(dir=runtime.NATIVE) as tmp:
        with runtime.instance(Path(tmp)) as (_, console, garden, _, push):
            def expect(start, name, text):
                runtime.wait(lambda: text in console.read_bytes()[start:].replace(b"\r\n", b"\n"), name)

            for target, _, page in profiles:
                push(page)
                output = {"print_return": b"first", "output": b"direct\nagain\n", "batch": b"batched\n",
                          "array_forward": b"AB2",
                          "build_arr": b"hello 5 ell 3\nHELLO\n3 cd 2 hello\n13 abcabc",
                          "array_print": b"1AB2", "sequence_print": b"AB1C2", "sequence_write": b"bcd",
                          "entropy": b"entropy: bounded reads without a device grant passed\n",
                          "constantprint": b"joined!\n", "custom_literal": b"ok",
                          "mixedprint": b"int -17 byte 7 flag true float 1.25\n", "ordered": b"inner 1\nouter 2\n",
                          "fullprint": "".join(str(i) for i in range(32)).encode()}
                faults = {"global_fault": b"assert failed", "global_panic": b"stopped",
                          "panic": b"before\nprobe panic\n", "nopsite": b"assert failed",
                          "callee": b"assert failed", "fault": b"assert failed",
                          "overflow": b"overflow", "negate": b"overflow",
                          "array_bounds": b"index out of bounds", "local_bounds": b"index out of bounds",
                          "scalar_bounds": b"index out of bounds", "counted_full": b"buffer full",
                          "badindex": b"index out of bounds", "badspan": b"slice out of bounds",
                          "nan": b"int out of range", "zero": b"division by zero", "narrow": b"i8 out of range",
                          "shift": b"shift by the width or more"}
                for name in [*cases, "large"]:
                    start = console.stat().st_size
                    # These cases have no persistent state. Reuse one label to stay within 64 pins.
                    result = garden("start", "-w", "60", push(images[name, target]), "entry")
                    if name in faults:
                        assert "faulted" in result, (name, result)
                        prefix = {"global_fault": b"init:1 ", "global_panic": b"",
                                  "callee": b"helper:2 ", "nopsite": b"main:3 ", "panic": b""}
                        site = prefix.get(name, b"main:2 ") + faults[name]
                        expect(start, name, site)
                    else:
                        assert "exited with 0" in result, (name, result)
                        if name in output:
                            expect(start, name, output[name])
                        if name == "hello":
                            runtime.wait(lambda: hello.HELLO.search(console.read_bytes()[start:].decode(
                                errors="replace").replace("\r\n", "\n")), name)
                print(len(cases) + 1 - len(faults), "normal exits and", len(faults), "fault sites passed")
            assert b"cc-service:" not in console.read_bytes()


if __name__ == "__main__":
    main()
