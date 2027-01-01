"""N8.5. Compare source-built entry points with the checked-stream control."""
import operator
from pathlib import Path
import re
import struct
import subprocess
import tempfile

import catalog
import exits
import hello
import lex
import linker
import models
import runtime
import snapshot
import source
import suite
import test


# The checked stream has the C compiler's stack releases. Native G gives a
# stack back earlier, so these differ from their control. All but guest run.
# Its compile function runs in rebuild's image.
RELEASES = set("""
    arg_hold arg_set arr_try array_clone array_params array_receive_loop array_recv array_ref array_ref_copy
    array_select array_send buffer_param buffer_record buffer_ref_copy build_arr build_buffer build_lend_some
    build_move build_trim build_trim_return build_type_names byte_loop byte_results bytes_grow cap_kind
    channel_bytes channel_options channel_record channel_replace channel_retire choice_name compiler.bytes
    compiler.messages compiler.multi compiler.packets compiler.ssa copy_records dead_copy each_row
    encode_argument encode_block_iter event_enum event_fixed event_lost event_scalar event_tag generic_buffer
    grow grow_arms grow_calls grow_closed grow_copy grow_copy_trim grow_disjoint grow_held grow_index
    grow_init grow_iterable grow_length grow_loop grow_nested grow_outer grow_param grow_rebind grow_replace
    grow_scalar grow_scope guest index_scene mail_batch matrix_push maybe_pack memio_dyn memory_atomic
    model.tests.llm_gguf.main model.tests.llm_tok.main opt_array opt_bytes opt_call opt_encode packed_empty
    packed_end packed_for packed_inbox packed_lost packed_owned packed_queued packed_recv packed_result
    receive_again record_append record_buffer_call record_entry record_iterator record_pending ride_cases
    rows_replace sel_block sel_later sel_name sel_optname sequence_length sequence_print sequence_project
    sequence_return sized_bind sized_direct sized_msg sized_offer sized_select split_messages
    split_raw_return split_send splitbuf_assign splitbuf_copy splitbuf_ctor splitbuf_local splitbuf_param
    splitbuf_run splitbuf_value src.tests.llm_gguf.main src.tests.llm_tok.main stack_sizes tails task_buffers task_pair
    task_reuse trim_after_call trim_convert trim_element trim_generic trim_match trim_other_param trim_pair
    trim_record_assign trim_record_read trim_result trim_then_push try_gate tuple_buffer view_field_buffer
    view_field_ref
""".split())
# Assigning a whole record with slices appends to its stack. The checked
# stream still starts that stack over. It also clears a nested record that
# is given every field. And it copies an optional channel that try only
# lends to a send or a receive. So these differ from their control.
DIFFERENT = {"held_copy", "set_copy", "set_literal", "set_record",
             "nested_order", "nested_replace", "nested_slices",
             "port_store", "try_channel", "try_port"}


def inputs(directory):
    target = (directory / "target.bin").read_bytes()
    page = (directory / "linker/runtime.bin").read_bytes()
    sdk = (directory / "guest/sdk").read_bytes()
    return target, sdk, page


def application(tree, name, profile):
    target, sdk, page = profile
    root, data, _ = snapshot.source(tree, name)
    return struct.pack("<I", 0xfffffff8) + root + lex.unit(data) + target + lex.unit(page) + sdk


def scalar_entries(tree):
    # Each selected child checks the argument after the real first-message
    # handoff. Include high bits and negative values at each native width.
    values = {"int": "-4294967297", "i8": "-119", "byte": "254", "i16": "-256", "u16": "65534",
              "i32": "-8765432", "u32": "4100000000", "u64": "0xffffffffffffffff",
              "bool": "true", "f32": "1.25", "float": "-1.125"}
    workers = "".join(f"fn check_{ty} x {ty} = {{ assert x == {x} }}\n" for ty, x in values.items())
    calls = "".join(f"  let c_{ty} = try spawn prog check_{ty} ({x})\n  assert try await c_{ty} == 0\n"
                    for ty, x in values.items())
    (tree / "probe.g").write_text(workers + "fn main = {\n" + calls + "}\n")
    requests = {}
    for name in ["main", *("check_" + ty for ty in values)]:
        root, pack, _, _ = snapshot.freeze(tree, "probe." + name)
        requests["scalar_" + name] = struct.pack("<I", 0xfffffff8) + root + lex.unit(pack)
    return requests


def argument_entries(tree):
    text = Path("tests/compiler/program_arguments.g").read_text()
    (tree / "probe.g").write_text(text)
    (tree / "prelude.g").write_bytes(Path("src/prelude.g").read_bytes())
    requests = {}
    for name in ["main", *sorted(set(re.findall(r"spawn prog (\w+)", text)))]:
        root, pack, _, _ = snapshot.freeze(tree, "probe." + name)
        requests["argument_" + name] = struct.pack("<I", 0xfffffff8) + root + lex.unit(pack)
    return requests


def argument_runs(home, arguments, images, target):
    # C's programs and native ones start each other. Each pairing prints
    # the same lines and stops at the same send.
    tree = home / "tree"
    tree.mkdir()
    argument_entries(tree)
    paths = {}
    for name in arguments:
        program = name.removeprefix("argument_")
        for compiler in ("c", "native"):
            out = home / compiler / program
            out.mkdir(parents=True)
            main = out / "main.c"
            subprocess.run(["_build/lang", "check", tree, "probe." + program, out / "app.deps"], check=True)
            paths[compiler, program] = out / "app.bin"
            if compiler == "c":
                with main.open("wb") as f:
                    subprocess.run(["_build/lang", "build", tree, "probe." + program], stdout=f, check=True)
                subprocess.run(["_build/app-backend", "--direct", "_build/app.env", main, out], check=True)
            else:
                paths[compiler, program].write_bytes(images[name, target])
    lines = suite.markers(Path("tests/compiler/program_arguments.g"), "run")
    for caller in ("c", "native"):
        for callee in ("c", "native"):
            parent = paths[caller, "main"]
            args = ["python3", "tools/selection.py", "0", parent]
            for (compiler, program), path in paths.items():
                if compiler == callee and program != "main":
                    args.extend(["--bind", f"probe.{program}={path}"])
            choice = subprocess.check_output(args, text=True).strip()
            log = subprocess.run(["./run.sh", "incognito=1", choice, parent], stdout=subprocess.PIPE,
                                 stderr=subprocess.STDOUT, timeout=90).stdout.decode(errors="replace").replace("\r\n", "\n")
            at = -1
            for line in lines:
                at = log.find(line + "\n", at + 1)
                assert at >= 0, (caller, callee, line, log[-3000:])
            assert log.count(": fault:") == 1 and "never\n" not in log, log[-3000:]


def main(scanners=lex.main):
    subprocess.run([*source.MAKE, "guest-input", test.BUILD / "snapshot", test.BUILD / "export"], check=True)
    subprocess.run([*source.MAKE, "TARGET=web", "guest-input"], check=True)
    with tempfile.TemporaryDirectory(dir=test.BUILD) as tmp:
        qualify(Path(tmp).resolve().relative_to(Path.cwd()), scanners)


def qualify(model_dir, scanners):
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
    # Each call needs a fresh local above x. The last call writes x
    # itself and must remain in main when the others are outlined.
    outlined = "call { var a = 0; " + "a = a + 1; " * 35 + "n = n + a }; "
    index = "{ for _ in 0..2 { n = n + 1 }; assert n == 2; 0 }"
    base = '({ n = 0; "a" })'
    prelude = Path("src/prelude.g").read_text()
    shader = subprocess.check_output(["python3", "tools/blobid.py", "src/std/paint.wgsl"], text=True).strip()
    long_name = "k" * 64
    cases = {}
    peers = [("ask", "answer"), ("route", "reply"), ("sender", "receiver"), ("mailbox", "mailbox"),
             ("split_bound", "split_bound"),
             ("split_return", "split_scope"), ("split_branch", "split_assign"),
             ("send_word", "receive_word"), ("split_send", "split_reply"),
             ("split_messages", "compiler.messages"), ("compiler.grants", "compiler.grant_reader")]
    page_source = "type Row = rec a buffer 2 int\nglobal rows arr 2 Row\nfn page n int -> ref Row = ref rows[n]\n"
    grown = "type E = rec m buffer int\nglobal g E\nfn put e ref int, n int = { e = n }\nfn main = { push g.m 1; "
    forward = ('fn main = { let tx, rx = channel opt wchan int 1; let out, input = channel int 1; '
               'try send tx (Some out); drop tx; for v in rx { let tx2, rx2 = channel opt wchan int')
    closed = '; drop rx2 }; select { recv input _ => {}; default => panic "open" } }'
    for name, body in [
        ("packed_projection", 'type R = rec key arr 2 byte\ntype H = rec items slice R\n'
                              'fn part h ref H -> str = h.items[0].key[1..2]\n'
                              'fn sum s str -> int = { var n = 0; for b in s { n = n + int b }; n }\n'
                              'fn main = { var a = arr 1 R; var k = arr 2 byte; k[0] = 1; k[1] = 2; '
                              'a[0] = R { k }; var h = H { a[0..1] }; let b = part h; '
                              'assert sum h.items[0].key == 3; assert h.items[0].key.len == 2; '
                              'assert h.items[0].key[0] == 1 && sum b == 2 }'),
        ("split_raw", 'fn main p cap Mailbox = { let tx, rx = std.mailbox.split arr byte p; '
                      'let first = try recv rx; let second = try recv rx; assert first.len == 8 && second.len == 4; '
                      'let m = try memcreate 4096; var b = buffer 4 byte; push b 111; '
                      'try sendraw tx b[0..b.len] (Some ({ push b 107; m })); '
                      'let last = try recv rx; assert last.len == 8 && last[4] == 42 }'),
        ("split_raw_clone", 'fn main p cap Mailbox = { let tx, rx = std.mailbox.split arr byte p; '
                            'let _ = try recv rx; let _ = try recv rx; let m = try memcreate 4096; '
                            'try sendraw tx "ok" (Some (clone m)); assert memsize m == 4096; '
                            'let last = try recv rx; assert last.len == 8 && last[4] == 42 }'),
        ("split_saved", 'fn main p cap Mailbox = { let saved = Some p; let tx, rx = std.mailbox.split arr byte (try saved); '
                        'let _ = try recv rx; let _ = try recv rx; let m = try memcreate 4096; '
                        'try sendraw tx "ok" (Some (clone m)); assert memsize m == 4096; '
                        'let last = try recv rx; assert last.len == 8 && last[4] == 42 }'),
        ("split_share", 'type Reply = rec text str\n'
                        'fn main p cap Mailbox = { let tx, rx = std.mailbox.split arr byte p; '
                        'var out = tx; let first = try recv rx; let second = try recv rx; '
                        'assert first.len == 8 && second.len == 4; var m = try memcreate 4096; '
                        'let reply = Reply { "ok" }; assert std.mailbox.share out reply.text m >= 0; '
                        'assert memsize m == 4096; let last = try recv rx; assert last.len == 8 && last[4] == 42 }'),
        ("packed_iteration", 'type R = rec data str\n'
                             'fn sum s str -> int = { var n = 0; for b in s { n = n + int b }; n }\n'
                             'fn main = { let r = R { "abc" }; assert sum r.data == 294; '
                             'var n = 0; for b in r.data { n = n + int b }; assert n == 294 }'),
        ("send_word", "fn send_value tx wchan int = { try send tx 42 }\n"
                      "fn main p wchan int = { send_value (clone p); drop p }"),
        ("receive_word", "fn get rx rchan int -> int = try recv rx\n"
                         "fn main p rchan int = { assert get p == 42 }"),
        ("split_send", 'fn main p cap Mailbox = { let tx, rx = std.mailbox.split arr byte p; '
                       'try send tx (copy "abc"); let b = try recv rx; assert b.len == 3 && b[2] == 99 }'),
        ("split_reply", "fn main p cap Mailbox = { let tx, rx = std.mailbox.split arr byte p; "
                        "let a = try recv rx; assert a.len == 3 && a[0] == 97; try send tx a }"),
        ("split_messages", "type Hello = rec kind u32, n i32, ok bool\n"
                           "fn main p cap Mailbox = { let tx, rx = std.mailbox.split arr byte p; "
                           "try send tx (encode Hello { 3, 0, true }); try send tx (encode Hello { 1, 13, true }); "
                           "let a = try decode Hello (try recv rx); assert a.n == 42 && a.ok; "
                           "let b = try decode Hello (try recv rx); assert b.n == 7 && b.ok; "
                           "let c = try decode Hello (try recv rx); assert c.kind == 3 && !c.ok }"),
        ("channel_options", '{ let tx, rx = channel arr byte 2; try send tx (copy "abc"); '
                            'try send tx (copy "xy"); drop tx; let a = recv rx; let b = recv rx; '
                            'if let first = a then { let second = try b; assert first.len == 3 && first[0] == 97 '
                            '&& second[0] == 120 } else assert false; if recv rx then assert false }'),
        ("channel_replace", '{ let tx, rx = channel arr byte 2; try send tx (copy "abc"); '
                            'try send tx (copy "xy"); var a = recv rx; if let first = a then assert first.len == 3; '
                            'a = recv rx; if let b = a then assert b.len == 2 else assert false }'),
        ("channel_record", "type Input = rec rx rchan arr byte, pos int, pending arr byte\n"
                           "fn read p ref Input = { p.pending = try recv p.rx; p.pos = p.pending.len }\n"
                           "fn main = { let tx, rx = channel arr byte 1; var p = Input { rx = rx }; "
                           'try send tx (copy "abc"); read p; assert p.pos == 3 && p.pending[0] == 97; '
                           'try send tx (copy "xy"); read p; assert p.pos == 2 && p.pending[1] == 121 }'),
        ("channel_retire", "type Ports = rec a wchan int, b rchan int, payload arr byte\n"
                           "fn consume p Ports = { try send p.a 8; assert try recv p.b == 8 }\n"
                           "fn main = { for i in 0..4000 { let tx, rx = channel int 1; "
                           "let p = Ports { a = tx, b = rx }; if i % 2 == 0 then consume p "
                           "else { let q = p; assert q.payload.len == 0 } } }"),
        ("memory_record", "type R = rec mem cap Memory, tail arr byte\n"
                          "fn main = { let m = try memcreate 4096; let r = R { mem = m }; "
                          "let a = try map r.mem; assert a.len == 4096 }"),
        ("memory_region", "type Region = rec memory cap Memory, data view byte in memory\n"
                          "fn create -> Region = { let m = try memcreate 4096; let d = try map m; "
                          "d[0] = 42; Region { m, d } }\n"
                          "fn main = { let r = create (); assert r.data.len == 4096 && r.data[0] == 42 }"),
        ("memory_replace", "type Box = rec m cap Memory, n int\n"
                           "fn consume b Box = { assert b.n == 2 && memsize b.m == 8192 }\n"
                           "fn main = { let m = try memcreate 4096; var r = Box { m, 1 }; "
                           "let z = try memcreate 8192; let b = Box { z, 2 }; r = b; consume r }"),
        ("channel_pair_record", "type Pair = rec tx wchan int, rx rchan int\n"
                                "fn main = { let tx, rx = channel int 1; let p = Pair { tx, rx }; "
                                "try send p.tx 8; assert try recv p.rx == 8 }"),
        ("mail_bytes", 'type Row = rec text str\nfn main = { let out, input = channel arr byte 1; '
                       'var tx = out; var rx = input; let row = Row { "abc" }; '
                       'assert std.mailbox.submit tx row.text == 0; assert std.mailbox.prefetch rx 1; '
                       'let b = try recv rx; assert b.len == 3 && b[1] == 98 }'),
        ("optional_message", 'fn main = { let tx, rx = channel opt wchan int 2; let out, input = channel int 1; '
                             'try send tx None; try send tx (Some out); let a = try recv rx; if let _ = a then panic "present"; '
                             'let b = try recv rx; let port = try b; try send port 22; assert try recv input == 22 }'),
        ("optional_closed", 'fn main = { let tx, rx = channel opt wchan int 1; drop tx; '
                            'if let _ = recv rx then panic "closed" }'),
        ("optional_lost", 'fn main = { let tx, rx = channel opt wchan int 1; let out, input = channel int 1; '
                          'try send tx (Some out); if let _ = recv rx then {} else panic "closed"; '
                          'if let _ = recv input then panic "open" }'),
        ("offer_return", 'fn offer tx wchan wchan int, out wchan int, stop bool = { select { send tx out _ => panic "sent"; '
                         'until { if stop then return; monotime () } => {} } }\n'
                         'fn main = { let tx, rx = channel wchan int; let out, input = channel int; '
                         'offer tx out true; drop rx; if let _ = recv input then panic "leaked" }'),
        ("offer_escape", 'fn main = { let tx, rx = channel wchan int; let out, input = channel int; '
                         'loop { select { send tx (clone out) _ => panic "sent"; until { if true then break; monotime () } => {} }; '
                         'break }; drop out; drop rx; if let _ = recv input then panic "leaked" }'),
        ("offer_endpoint", 'fn main = { let tx, rx = channel wchan int 1; let out, input = channel int 1; '
                           'select { send tx out ok => try ok }; let other = try recv rx; try send other 42; assert try recv input == 42 }'),
        ("pick_ignored", 'fn main = { let tx, rx = channel wchan int 1; let sender, answer = channel int 1; '
                         'try send tx sender; select { recv rx _ => {} }; if let _ = recv answer then panic "unexpected" }'),
        ("pick_record", "type Pair = rec i int, m cap Memory\n"
                        "fn main = { let tx, rx = channel Pair 1; try send tx Pair { 1, try memcreate 4096 }; "
                        'select { recv rx v => { let pair = try v; assert memsize pair.m == 4096 }; default => panic "unexpected" } }'),
        ("pick_bound", "type Pair = rec i int, m cap Memory\n"
                       "fn main = { let tx, rx = channel Pair 1; try send tx Pair { 1, try memcreate 4096 }; "
                       'select { recv rx v => if let pair = v then assert memsize pair.m == 4096; default => panic "unexpected" } }'),
        ("pick_discard", "type Pair = rec i int, m cap Memory\n"
                         "fn main = { let tx, rx = channel Pair 1; try send tx Pair { 1, try memcreate 4096 }; "
                         'select { recv rx _ => { }; default => panic "unexpected" } }'),
        ("opt_send", 'type H = rec tx opt wchan int\n'
                     'fn main = { let tx, rx = channel int 1; let h = H { Some tx }; '
                     'select { send h.tx 42 ok => assert ok; default => panic "missed" }; assert try recv rx == 42 }'),
        ("opt_none", 'type H = rec tx opt wchan int\n'
                     'fn main = { let h = H { }; var seen = false; select { send h.tx { seen = true; '
                     '42 } _ => panic "sent"; default => { } }; assert !seen }'),
        ("opt_recv", 'fn main = { let tx, rx = channel int 1; let port = Some rx; try send tx 42; '
                     'select { recv port got => assert try got == 42; default => panic "missed" } }'),
        ("opt_field", 'type H = rec rx opt rchan int\n'
                      'fn main = { let tx, rx = channel int 1; let h = H { Some rx }; try send tx 42; '
                      'select { recv h.rx got => assert try got == 42; default => panic "missed" } }'),
        ("opt_cell", 'fn child = exit 42\n'
                     'fn main = { let job = spawn cell child; select { await job code => assert try code == 42 } }'),
        ("opt_u32", 'type H = rec tx opt wchan u32\n'
                    'fn main = { let tx, rx = channel u32 1; let h = H { Some tx }; '
                    'select { send h.tx (u32 42) ok => assert ok; default => panic "missed" }; '
                    'assert try recv rx == 42 }'),
        ("opt_bool", 'fn main = { let tx, rx = channel bool 1; let h = Some tx; select { send h true ok => assert ok; '
                     'default => panic "missed" }; assert try recv rx }'),
        ("opt_never", 'type H = rec tx opt wchan int\n'
                      'fn main = { let h = H { }; select { send h.tx { panic "evaluated" } _ => panic "sent"; '
                      'default => { } } }'),
        ("packed_closed", 'type Reply = rec data str\n'
                          'fn main = { let tx, rx = channel Reply 1; drop rx; assert !(send tx Reply { "test" }) }'),
        ("packed_queued", 'type Reply = rec data str\n'
                          'fn main = { let tx, rx = channel Reply 1; try send tx Reply { "test" }; drop rx }'),
        ("packed_owned", 'type Reply = rec data str, output opt cap Memory\n'
                         'fn main = { let tx, rx = channel Reply 1; '
                         'try send tx Reply { "test", Some (try memcreate 4096) }; drop rx }'),
        ("packed_empty", 'type Reply = rec size int, output opt cap Memory, why str\n'
                         'fn main = { let tx, rx = channel Reply 1; try send tx Reply { 0, None, "test" }; drop rx }'),
        ("packed_lost", 'type Reply = rec data str, out wchan int\n'
                        'fn main = { let tx, rx = channel Reply 1; let out, input = channel int 1; '
                        'try send tx Reply { "test", out }; drop rx; if let _ = recv input then panic "bad" }'),
        ("packed_recv", 'type Reply = rec data str\n'
                        'fn main = { let tx, rx = channel Reply 1; try send tx Reply { "test" }; let reply = try recv rx; '
                        'assert reply.data.len == 4 && reply.data[0] == 116 }'),
        ("packed_inbox", 'type Reply = rec data str, output cap Memory\n'
                         'fn main = { let tx, rx = channel Reply 1; try send tx Reply { "test", try memcreate 4096 }; '
                         'let reply = try recv rx; assert reply.data.len == 4 && reply.data[0] == 116; '
                         'assert memsize reply.output == 4096 }'),
        ("packed_end", 'type Reply = rec data str, out wchan int\n'
                       'fn main = { let tx, rx = channel Reply 1; let out, input = channel int 1; '
                       'try send tx Reply { "test", out }; let reply = try recv rx; try send reply.out 42; '
                       'assert try recv input == 42 }'),
        ("packed_result", 'type Reply = rec size int, output opt cap Memory, why str\n'
                          'fn main = { let tx, rx = channel Reply 1; try send tx Reply { 0, None, "test" }; '
                          'let reply = try recv rx; assert reply.why.len == 4 && reply.why[3] == 116 }'),
        ("record_send", 'type Reply = rec data int, out wchan int\n'
                        'fn main = { let tx, rx = channel Reply 1; let out, input = channel int 1; '
                        'select { send tx Reply { 42, out } ok => assert ok }; let reply = try recv rx; '
                        'try send reply.out reply.data; assert try recv input == 42 }'),
        ("record_memory", 'type Reply = rec data cap Memory\n'
                          'fn main = { let tx, rx = channel Reply 1; '
                          'select { send tx Reply { try memcreate 4096 } ok => assert ok }; let reply = try recv rx; '
                          'assert memsize reply.data == 4096 }'),
        ("record_lost", 'type Reply = rec out wchan int\n'
                        'fn main = { let tx, rx = channel Reply; let out, input = channel int 1; '
                        'select { send tx Reply { out } _ => panic "sent"; default => {} }; '
                        'if let _ = recv input then panic "bad"; drop rx }'),
        ("record_break", 'type Reply = rec out wchan int\n'
                         'fn main = { let tx, rx = channel Reply; let out, input = channel int 1; '
                         'loop { select { send tx Reply { clone out } _ => panic "sent"; until { if true then break; '
                         'monotime () } => {} } }; drop out; if let _ = recv input then panic "bad"; drop rx }'),
        ("record_bound", 'type Reply = rec out wchan int\n'
                         'fn main = { let tx, rx = channel Reply; let out, input = channel int 1; '
                         'let reply = Reply { out }; select { send tx reply _ => panic "sent"; default => {} }; '
                         'if let _ = recv input then panic "bad"; drop rx }'),
        ("array_send", 'fn main = { let tx, rx = channel arr u32 1; var a = arr 2 u32; a[1] = 42; '
                       'try send tx (copy a[0..2]); let data = try recv rx; assert data.len == 2 && data[1] == 42 }'),
        ("array_select", 'type Point = rec x u16, y u16\n'
                         'fn main = { let tx, rx = channel arr Point 1; var a = arr 2 Point; a[1] = Point { 17, 23 }; '
                         'select { send tx (copy a[0..2]) ok => assert ok }; '
                         'select { recv rx batch => { let data = try batch; assert data.len == 2 && data[1].x == 17 } } }'),
        ("array_recv", 'fn main = { let tx, rx = channel arr int 1; var a = arr 2 int; a[1] = 42; '
                       'try send tx (copy a[0..2]); if let data = recv rx then assert data[1] == 42 else panic "missing" }'),
        ("array_receive_loop", 'fn main = { let tx, rx = channel arr int 1; var a = arr 2 int; a[1] = 42; '
                       'try send tx (copy a[0..2]); drop tx; var sum = 0; for data in rx { sum = sum + data[1] }; '
                       'assert sum == 42 }'),
        ("opt_array", 'fn main = { let tx, rx = channel arr u32 1; let active = Some tx; var a = arr 2 u32; a[1] = 42; '
                      'select { send active (copy a[0..2]) ok => assert ok }; let data = try recv rx; '
                      'assert data[1] == 42 }'),
        ("opt_bytes", 'fn main = { let tx, rx = channel arr byte 1; let active = Some tx; '
                      'select { send active (copy "hi") ok => assert ok }; let data = try recv rx; assert data.len == 2 }'),
        ("opt_encode", 'type H = rec tx opt wchan arr byte\n'
                       'global calls int\n'
                       'fn pick -> int = { calls = calls + 1; 42 }\n'
                       'fn main = { let h = H {}; select { send h.tx (encode (pick ())) _ => panic "sent"; '
                       'default => {} }; assert calls == 0 }'),
        ("opt_struct", 'type Pair = rec a int, b int\n'
                       'fn main = { let tx, rx = channel Pair 1; let active = Some tx; '
                       'select { send active Pair { 3, 42 } ok => assert ok }; let data = try recv rx; '
                       'assert data.b == 42 }'),
        ("opt_bound", 'type Pair = rec a int, b int\n'
                      'fn main = { let tx, rx = channel Pair 1; let active = Some tx; let pair = Pair { 3, 42 }; '
                      'select { send active pair ok => assert ok }; let data = try recv rx; assert data.b == 42 }'),
        ("opt_action", 'type Action = enum#u32 Read#1 | Write#2\n'
                       'fn main = { let tx, rx = channel Action 1; let active = Some tx; '
                       'select { send active Write ok => assert ok }; assert try recv rx == Write }'),
        ("opt_call", 'fn packet -> arr byte = copy "test"\n'
                     'fn main = { let tx, rx = channel arr byte 1; let active = Some tx; '
                     'select { send active (packet ()) ok => assert ok }; let data = try recv rx; assert data.len == 4 }'),
        ("port_global", 'global port opt wchan int\n'
                        'fn main = { let tx, rx = channel int 1; port = Some tx; select { send port 42 ok => assert ok }; '
                        'assert try recv rx == 42; port = None; if let _ = recv rx then panic "open" }'),
        ("port_record", 'type Ports = rec out opt wchan int, input opt rchan int\nglobal ports Ports\n'
                        'fn main = { let tx, rx = channel int; let a, b = channel int; '
                        'ports = Ports { Some tx, Some b }; ports = Ports {}; '
                        'select { recv rx v => if let _ = v then panic "data"; default => panic "writer leaked" }; '
                        'select { send a 1 ok => assert !ok; default => panic "reader leaked" } }'),
        ("port_nested", 'type Port = rec tx wchan int\ntype Holder = rec port opt opt Port\n'
                        'global current Holder\nfn main = { current = Holder {} }'),
        ("port_reset", 'type Pair = rec out opt wchan int\n'
                       'fn main = { let tx, rx = channel int 1; var p = Pair {}; p.out = Some tx; '
                       'select { send p.out 42 ok => assert ok }; assert try recv rx == 42; p.out = None; '
                       'if let _ = recv rx then panic "open" }'),
        ("port_new", 'type Pair = rec out opt wchan int\n'
                     'fn main = { let tx, rx = channel int 1; var p = Pair { Some tx }; let a, b = channel int 1; '
                     'p.out = Some a; if let _ = recv rx then panic "open"; select { send p.out 42 ok => assert ok }; '
                     'assert try recv b == 42 }'),
        ("port_reader", 'global port opt rchan int\n'
                        'fn main = { let tx, rx = channel int 1; port = Some rx; try send tx 42; '
                        'select { recv port v => assert try v == 42 }; port = None; assert !(send tx 1) }'),
        ("port_local", 'fn main = { let tx, rx = channel int 1; var port = Some tx; let a, b = channel int 1; '
                       'port = Some a; if let _ = recv rx then panic "open"; select { send port 42 ok => assert ok }; '
                       'assert try recv b == 42; port = None; if let _ = recv b then panic "open" }'),
        ("port_memory", 'fn main = { var m = Some (try memcreate 4096); m = Some (try memcreate 8192); let block = try m; '
                        'assert memsize block == 8192 }'),
        ("index_global", 'global ports buffer 1 wchan int\n'
                         'fn main = { let tx, rx = channel int 1; push ports tx; '
                         'select { send ports[0] 42 ok => assert ok }; assert try recv rx == 42; trim ports; '
                         'if let _ = recv rx then panic "open" }'),
        ("index_local", 'fn main = { var ports = buffer 1 wchan int; let tx, rx = channel int 1; push ports tx; '
                        'try send ports[0] 42; assert try recv rx == 42 }'),
        ("index_trim", 'fn main = { var ports = buffer 2 wchan int; let tx, rx = channel int 1; push ports (clone tx); '
                       'push ports tx; trim ports; if let _ = recv rx then panic "open" }'),
        ("index_reader", 'fn main = { let tx, rx = channel int 1; var ports = buffer 1 rchan int; push ports rx; '
                         'try send tx 42; select { recv ports[0] got => assert try got == 42 }; trim ports; '
                         'assert !(send tx 1) }'),
        ("index_scene", 'global ports buffer 1 wchan arr byte\n'
                        'fn main = { let tx, rx = channel arr byte 1; push ports (clone tx); '
                        'select { send ports[0] (encode (u32 42)) ok => assert ok }; let data = try recv rx; '
                        'assert try decode u32 data == 42; trim ports }'),
        ("packed_fixed", 'type Reply = rec key arr 2 int, data str\n'
                         'fn main = { var a = arr 2 int; a[0] = 42; let reply = Reply { a, { a[0] = 9; "held" } }; '
                         'assert reply.key[0] == 42 && a[0] == 9 }'),
        ("packed_last", 'type Reply = rec data str, key arr 2 int\n'
                        'fn main = { var a = arr 2 int; a[0] = 42; let reply = Reply { "held", a }; '
                        'assert reply.key[0] == 42 }'),
        ("if_owned", 'type Job = rec out wchan int\n'
                     'fn main = { let tx, rx = channel Job 1; let out, input = channel int 1; try send tx Job { out }; '
                     'if let job = recv rx then try send job.out 42; assert try recv input == 42 }'),
        ("if_empty", 'type Job = rec out wchan int\n'
                     'fn main = { let tx, rx = channel Job 1; drop tx; if let _ = recv rx then panic "open" }'),
        ("if_mem", 'type Job = rec data cap Memory\n'
                   'fn main = { let tx, rx = channel Job 1; try send tx Job { try memcreate 4096 }; '
                   'if let job = recv rx then assert memsize job.data == 4096 else panic "missing" }'),
        ("sized_msg", 'type E = rec id u16, body arr byte\n'
                      'fn main = { let tx, rx = channel E 1; try send tx E { 42, copy "hi" }; let v = try recv rx; '
                      'assert v.id == 42 && v.body.len == 2 }'),
        ("sized_name", 'type E = rec id u16, body arr byte\n'
                       'fn main = { let tx, rx = channel E 1; let data = E { 42, copy "hi" }; try send tx data; '
                       'let v = try recv rx; assert v.body[1] == 105 }'),
        ("sized_direct", 'type E = rec id u16, body arr byte\n'
                         'fn main = { let tx, rx = channel E 1; try send tx E { 42, copy "hi" }; '
                         'assert (try recv rx).id == 42 }'),
        ("sized_bind", 'type E = rec id u16, body arr byte\n'
                       'fn main = { let tx, rx = channel E 1; try send tx E { 42, copy "hi" }; '
                       'if let v = recv rx then assert v.id == 42 else panic "bad" }'),
        ("sized_select", 'type E = rec id u16, body arr byte\n'
                         'fn main = { let tx, rx = channel E 1; select { send tx E { 42, copy "hi" } ok => assert ok }; '
                         'select { recv rx m => { let v = try m; assert v.id == 42 && v.body[1] == 105 } } }'),
        ("sized_offer", 'type E = rec id u16, body arr byte\n'
                        'fn main = { let tx, rx = channel E 1; let e = E { 42, copy "hi" }; '
                        'select { send tx e ok => assert ok }; let v = try recv rx; assert v.body.len == 2 }'),
        ("event_enum", 'type Device = rec id u32\n'
                       'type E = enum Error device Device, kind u32, message arr byte | Lost device Device, reason u32, message arr byte\nfn main = { let tx, rx = channel E 1; try send tx Error { Device { 7 }, 1, copy "error" }; let e = try recv rx; match e { Error d k m => assert d.id == 7 && k == 1 && m[4] == 114; _ => panic "wrong" } }'),
        ("event_lost", 'type Device = rec id u32\n'
                       'type E = enum Error device Device, kind u32, message arr byte | Lost device Device, reason u32, message arr byte\nfn main = { let tx, rx = channel E 1; let lost = Lost { Device { 9 }, 2, copy "lost" }; select { send tx lost ok => try ok }; if let e = recv rx then match e { Lost d k m => assert d.id == 9 && k == 2 && m[3] == 116; _ => panic "wrong" } else panic "missing" }'),
        ("event_scalar", 'type Msg = enum A id int, data arr byte | B id int, len u32, data arr byte\n'
                         'fn main = { let tx, rx = channel Msg 1; try send tx B { 12, 2, copy "hi" }; '
                         'let v = select { recv rx packet => try packet }; '
                         'match v { B id n m => assert id == 12 && n == 2 && m.len == 2; _ => panic "wrong" } }'),
        ("event_fixed", 'type Msg = enum A data arr byte | B id int\n'
                        'fn main = { let tx, rx = channel Msg 1; try send tx B { 42 }; let v = try recv rx; '
                        'match v { B id => assert id == 42; _ => panic "wrong" } }'),
        ("event_tag", 'type Msg = enum A data arr byte | B\n'
                      'fn main = { let tx, rx = channel Msg 1; try send tx B; let v = try recv rx; match v { B => { }; '
                      '_ => panic "wrong" } }'),
        ("event_copy", 'type Msg = enum A data arr byte | B id int\n'
                       'fn main = { var x = A { copy "data" }; match x { A m => { x = B { 42 }; '
                       'assert m.len == 4 && m[1] == 97 }; _ => panic "wrong" } }'),
        ("grant_some", 'type S = rec tx opt wchan int, busy bool\n'
                       'fn new tx wchan int -> int, opt S = 42, Some S { Some tx, false }\n'
                       'fn main = { let tx, rx = channel int 1; let n, grant = new tx; assert n == 42; '
                       'var s = try grant; if let w = s.tx then try send w n; assert try recv rx == 42 }'),
        ("grant_none", 'type S = rec tx opt wchan int, busy bool\n'
                       'fn new -> int, opt S = 42, None\n'
                       'fn main = { let n, grant = new (); assert n == 42; if let _ = grant then panic "wrong" }'),
        ("grant_drop", 'type S = rec tx opt wchan int, busy bool\n'
                       'fn new tx wchan int -> int, opt S = 42, Some S { Some tx, false }\n'
                       'fn main = { let tx, rx = channel int 1; { let n, _ = new tx; assert n == 42 }; '
                       'if let _ = recv rx then panic "wrong" }'),
        ("grant_direct", 'type S = rec tx wchan int\n'
                         'fn new tx wchan int -> int, S = 42, S { tx }\n'
                         'fn main = { let tx, rx = channel int 1; let n, s = new tx; try send s.tx n; '
                         'assert try recv rx == 42 }'),
        ("grant_pair", 'fn new tx wchan int -> int, wchan int = 42, tx\n'
                       'fn main = { let tx, rx = channel int 1; let n, s = new tx; try send s n; '
                       'assert try recv rx == 42 }'),
        ("grant_option", 'type S = rec tx wchan int\n'
                         'fn new tx wchan int -> opt S = Some S { tx }\n'
                         'fn main = { let tx, rx = channel int 1; let grant = new tx; '
                         'if let s = grant then try send s.tx 42; assert try recv rx == 42 }'),
        ("split_bound", 'fn main p cap Mailbox = { let local = p; let tx, rx = std.mailbox.split int local; drop tx; '
                        'drop rx }'),
        ("cap_space", 'type Reply = rec space opt cap Space, data int\n'
                      'fn main = { let tx, rx = channel Reply 1; try send tx Reply { None, 42 }; let v = try recv rx; '
                      'assert v.data == 42; if v.space then panic "wrong" }'),
        ("cap_test", 'type Reply = rec m opt cap Memory\n'
                     'fn main = { let v = Reply { Some (try memcreate 4096) }; assert v.m; let b = try map v.m; '
                     'assert b.len == 4096 }'),
        ("cap_assign", 'type Reply = rec tx opt wchan int\n'
                       'fn main = { let tx, rx = channel int 1; var a = Reply { Some tx }; var b = Reply { None }; '
                       'b.tx = a.tx; if a.tx then panic "wrong"; if let w = b.tx then try send w 42; '
                       'assert try recv rx == 42 }'),
        ("cap_drop", 'type Reply = rec tx opt wchan int\n'
                     'fn main = { let tx, rx = channel int 1; let a = Reply { Some tx }; drop a; '
                     'if let _ = recv rx then panic "wrong" }'),
        ("cap_fixed", 'type Id = rec id int\n'
                      'type P = enum Kind value buffer 5 byte | Alias to opt Id\n'
                      'fn main = { let p = Alias { Some Id { 42 } }; match p { Alias to => assert (try to).id == 42; '
                      '_ => panic "wrong" } }'),
        ("cap_kind", 'type R = rec data str\n'
                     'type P = enum Kind value buffer 5 byte | Other\n'
                     'fn main = { var b = buffer 5 byte; push b 42; let p = Kind { b }; '
                     'match p { Kind v => { let r = R { v }; assert r.data[0] == 42 }; _ => panic "wrong" } }'),
        ("cap_copy", 'type Reply = rec m opt cap Memory, id int\n'
                     'fn main = { var r = Reply { Some (try memcreate 4096), 42 }; var p = Reply { r.m, r.id }; '
                     'if r.m then panic "wrong"; if let m = p.m then assert memsize m == 4096 && p.id == 42 }'),
        ("cap_block", 'type Ports = rec tx wchan int, rx rchan int\n'
                      'fn run body (fn ref Ports) = { let tx, rx = channel int 1; var p = Ports { tx, rx }; body p }\n'
                      'fn main = run { p => try send p.tx 42; assert try recv p.rx == 42 }'),
        ("growing_global", 'type Plan = rec n int, data buffer int\n'
                           'global plan Plan\n'
                           'fn main = { assert plan.data.len == 0; push plan.data 42; plan.n = 1; '
                           'assert plan.n == 1 && plan.data[0] == 42 }'),
        ("growing_ref", 'type Plan = rec n int, data buffer int\n'
                        'global plan Plan\n'
                        'fn append p ref Plan = { push p.data 42; p.n = 1 }\n'
                        'fn main = { append plan; assert plan.n == 1 && plan.data[0] == 42 }'),
        ("held_global", 'type Item = rec data str\n'
                        'global value Item\n'
                        'fn main = { assert value.data.len == 0; value.data = "abc"; assert value.data[1] == 98 }'),
        ("sized_global", 'type Item = rec data arr byte\n'
                         'global value Item\n'
                         'fn main = { assert value.data.len == 0; value.data = copy "abc"; assert value.data[1] == 98 }'),
        ("held_choice", 'type R = rec name str\n'
                        'fn make s str -> R = R { s }\n'
                        'fn get flag bool -> R = { let r = if flag then make "yes" else make "no"; r }\n'
                        'fn main = { let a = get true; let b = get false; assert a.name[2] == 115 && b.name.len == 2 }'),
        ("held_choose", 'type R = rec name str\n'
                        'fn main = { let a = R { "yes" }; let b = R { "no" }; let c = if a.name.len == 3 then a else b; '
                        'assert c.name[2] == 115 }'),
        ("asset_buffer", 'type A = rec id int, obj cap Memory\n'
                         'global assets buffer 2 A\n'
                         'fn main = { let a = A { 42, try memcreate 4096 }; push assets a; let m = clone assets[0].obj; '
                         'assert memsize m == 4096 && assets[0].id == 42; trim assets; assert assets.len == 0 }'),
        ("asset_drop", 'type A = rec tx wchan int, id int\n'
                       'fn main = { let tx, rx = channel int 1; { var a = buffer 2 A; push a A { tx, 42 }; '
                       'try send a[0].tx a[0].id }; assert try recv rx == 42; if let _ = recv rx then panic "leak" }'),
        ("asset_trim", 'type A = rec tx wchan int, id int\n'
                       'global a buffer 1 A\n'
                       'fn main = { let tx, rx = channel int 1; push a A { tx, 42 }; trim a; '
                       'if let _ = recv rx then panic "leak" }'),
        ("view_global", 'global a arr 8 int\n'
                        'global rows view int\n'
                        'fn set = { rows = a[1..3] }\nfn main = { set (); rows[1] = 42; assert a[2] == 42 && rows.len == 2 }'),
        ("view_choice", 'global a arr 4 int\n'
                        'global b arr 8 int\n'
                        'global rows view int\n'
                        'fn set pick bool = { rows = if pick then a[2..3] else b[1..3] }\n'
                        'fn main = { set false; rows[1] = 41; set true; rows[0] = 42; assert a[2] == 42 && b[2] == 41 }'),
        ("splitbuf_copy", 'type Item = rec name str, id int\n'
                          'fn main = { var a = buffer Item; let one = Item { "longer than sixteen bytes", 42 }; push a one; '
                          'var b = buffer Item; push b a[0]; trim a; assert b[0].id == 42 && b[0].name[1] == 111 }'),
        ("splitbuf_global", 'type Item = rec name str\n'
                            'global items buffer Item\n'
                            'fn main = { let one = Item { "word" }; push items one; assert items[0].name.len == 4; '
                            'trim items; assert items.len == 0 }'),
        ("splitbuf_ctor", 'type Item = rec name str, id int\n'
                          'fn main = { var a = buffer Item; push a Item { "abc", 42 }; '
                          'assert a[0].id == 42 && a[0].name.len == 3 }'),
        ("splitbuf_assign", 'type Item = rec name str\n'
                            'global items buffer Item\n'
                            'fn main = { var a = buffer Item; let one = Item { "longer than sixteen bytes" }; push a one; '
                            'items = a; trim a; assert items[0].name[1] == 111 }'),
        ("splitbuf_nested", 'type Item = rec name str, id int\n'
                            'global items buffer Item\n'
                            'fn grow -> int = { push items Item { "other", 1 }; 2 }\n'
                            'fn main = { push items Item { "one", grow () } }'),
        ("splitbuf_param", 'type Item = rec name str\n'
                           'fn add items ref buffer Item = { push items Item { "word" } }\n'
                           'fn main = { var items = buffer Item; add items; assert items[0].name.len == 4 }'),
        ("splitbuf_local", 'type Item = rec name str\n'
                           'fn main = { var a = buffer Item; push a Item { "longer than sixteen bytes" }; let b = a; trim a; '
                           'assert b[0].name[1] == 111 }'),
        ("splitbuf_run", 'type Line = rec name str, score int\n'
                         'type Item = rec line Line\n'
                         'fn main = { var a = buffer Item; let one = Line { "longer than sixteen bytes", 42 }; '
                         'push a Item { one }; assert a[0].line.name[1] == 111 && a[0].line.score == 42 }'),
        ("splitbuf_growth", Path("tests/compiler/held_growth.g").read_text()),
        ("splitbuf_value", 'type R = rec s str\n'
                           'fn first a buffer R -> int = a[0].s.len\n'
                           'fn main = { var a = buffer R; push a R { "abc" }; assert first a == 3 }'),
        ("splitbuf_return", 'type R = rec s str\n'
                            'fn make -> buffer R = { var a = buffer R; push a R { "text" }; a }\n'
                            'fn first a buffer R -> int = a[0].s.len\nfn main = { assert first (make ()) == 4 }'),
        ("splitbuf_empty", 'type R = rec s str\nfn size a buffer R -> int = a.len\nfn main = { assert size (buffer R) == 0 }'),
        ("unit_int", 'fn run body (fn) = { body (); assert true }\nfn num -> int = 42\nfn main = run { num () }'),
        ("unit_repeat", 'global n int\n'
                        'fn tap body (fn int) -> int = { body 42; n = n + 1; 42 }\n'
                        'fn main = { let a = tap { _ => tap { _ => }; tap { _ => } }; assert a == 42 && n == 3 }'),
        ("unit_record", 'type P = rec id int\n'
                        'fn run body (fn) = { body (); assert true }\nfn num -> P = P { 42 }\nfn main = run { num () }'),
        ("set_record", 'type R = rec name str\n'
                       'global r R\nfn make s str -> R = R { s }\nfn main = { r = make "word"; assert r.name.len == 4 }'),
        ("set_literal", 'type R = rec name str\nglobal r R\nfn main = { r = R { "yes" }; assert r.name[1] == 101 }'),
        ("set_copy", 'type R = rec name str\n'
                     'global r R\nfn main = { var a = R { "yes" }; r = a; a = R { "no" }; assert r.name[1] == 101 }'),
        ("scrub", Path("lang/test/scrub.g").read_text()),
        ("scrub_task", Path("tests/compiler/scrub_task.g").read_text()),
        ("scrub_ref", "scrub fn run x ref int -> bool = { x = 42; true }\n"
                      "fn main = { var x = 0; assert run x; assert x == 42 }"),
        ("arg_result", 'fn make -> arr byte = copy "abc"\n'
                       'fn read s str -> byte = s[2]\nfn main = { assert read (make ()) == 99 }'),
        ("arg_two", 'fn make s str -> arr byte = copy s\n'
                    'fn check a str, b str = { assert a[1] == 98 && b[1] == 121 }\n'
                    'fn main = check (make "abc") (make "xyz")'),
        ("arg_buf", 'fn make -> buffer int = { var b = buffer int; push b 42; b }\n'
                    'fn read s slice int -> int = s[0]\nfn main = { assert read (make ()) == 42 }'),
        ("arg_return", 'fn make -> arr byte = copy "abc"\n'
                       'fn pass -> arr byte = make ()\n'
                       'fn read s str -> byte = s[2]\nfn main = { assert read (pass ()) == 99 }'),
        ("arg_set", 'type R = rec a slice int\n'
                    'fn make -> buffer int = { var b = buffer int; push b 42; b }\n'
                    'fn main = { var r = R { }; r.a = make (); assert r.a[0] == 42 }'),
        ("arg_hold", 'type R = rec a str\n'
                     'fn make -> arr byte = copy "123"\nfn main = { let r = R { make () }; assert r.a[0] == 49 }'),
        ("bound_index", 'global rows arr 2 buffer 4 int\n'
                        'fn main = { let r = ref rows[1]; push r 42; assert r[0] == 42; trim r; assert r.len == 0 }'),
        ("bound_arg", 'fn add r ref buffer 3 int = { push r 42 }\n'
                      'fn main = { var rows = arr 2 buffer 3 int; add rows[0]; let r = ref rows[0]; assert r[0] == 42 }'),
        ("arr_replace", 'fn make s str -> arr byte = copy s\n'
                        'fn main = { var a = make "one"; a = make "two"; assert a[0] == 116 }'),
        ("arr_try", 'fn first a arr byte -> byte = a[0]\n'
                    'fn main = { let tx, rx = channel arr byte 1; try send tx (copy "a"); '
                    'select { recv rx msg => assert first (try msg) == 97 } }'),
        ("unit_last", 'type P = rec id int\n'
                      'global n int\n'
                      'fn tap body (fn P) -> P = { let p = P { 42 }; body p; n = n + 1; p }\n'
                      'fn main = { let a = tap { _ => tap { _ => }; tap { _ => } }; assert a.id == 42 && n == 3 }'),
        ("ring_drop", 'type R = rec tx wchan int\n'
                      'type W = rec r opt R\n'
                      'fn main = { let tx, rx = channel int 1; { let w = W { Some R { tx } }; assert w.r }; '
                      'if let _ = recv rx then panic "leak" }'),
        ("ring_move", 'type R = rec tx wchan int\n'
                      'type W = rec r opt R\n'
                      'fn main = { let tx, rx = channel int 1; var w = W { Some R { tx } }; '
                      'if let r = w.r then { try send r.tx 42; w.r = Some r }; assert try recv rx == 42; w.r = None; '
                      'if let _ = recv rx then panic "leak" }'),
        ("ring_map", 'type R = rec mem cap Memory, data view byte in mem\n'
                     'type W = rec r opt R\n'
                     'fn main = { let m = try memcreate 4096; let bytes = try map byte m; bytes[0] = 42; '
                     'var w = W { Some R { m, bytes } }; if let r = w.r then { assert r.data[0] == 42; '
                     'w.r = Some r } else panic "missing" }'),
        ("owner_array", 'type Box = rec tx wchan int\n'
                        'fn main = { let tx, rx = channel int 1; { var a = arr 2 opt Box; a[1] = Some Box { tx }; '
                        'if let b = a[1] then { try send b.tx 42; a[0] = Some b } }; assert try recv rx == 42; '
                        'if let _ = recv rx then panic "leak" }'),
        ("owner_matrix", 'type Box = rec tx wchan int\n'
                         'type Row = arr 2 opt Box\n'
                         'fn store row ref Row, tx wchan int = { row[1] = Some Box { tx } }\n'
                         'fn main = { let tx, rx = channel int 1; { var a = arr 1 Row; store a[0] tx }; '
                         'if let _ = recv rx then panic "leak" }'),
        ("owner_table", 'type Box = rec tx wchan int\n'
                        'type Table = rec a arr 2 opt Box\n'
                        'fn main = { let tx, rx = channel int 1; { var tab = Table { }; tab.a[0] = Some Box { tx } }; '
                        'if let _ = recv rx then panic "leak" }'),
        ("owner_choice", 'type Box = rec tx wchan int, id int\n'
                         'type Table = rec a arr 2 opt Box\n'
                         'fn read tab ref Table, k int = { let b = if k == 0 then tab.a[0] else tab.a[1]; '
                         'if b then assert b.id == 42; tab.a[k] = b }\n'
                         'fn main = { let tx, rx = channel int 1; { var t = Table {}; t.a[0] = Some Box { tx, 42 }; '
                         'read t 0 }; if let _ = recv rx then panic "leak" }'),
        ("owner_replace", 'type Box = rec tx opt wchan int\n'
                          'global a arr 2 Box\n'
                          'fn main = { let tx, rx = channel int 1; a[1] = Box { Some tx }; a[1] = Box {}; '
                          'if let _ = recv rx then panic "leak" }'),
        ("select_result", 'type R = rec value int\n'
                          'fn main = { let tx, rx = channel int 1; try send tx 42; '
                          'let a = select { recv rx n => R { try n }; default => R { } }; assert a.value == 42 }'),
        ("select_field", 'type R = rec value int\n'
                         'type T = rec a R\n'
                         'fn read rx rchan T -> R = select { recv rx v => (try v).a; default => R { 99 } }\n'
                         'fn main = { let tx, rx = channel T 1; try send tx T { R { 42 } }; '
                         'assert (read (clone rx)).value == 42; assert (read (clone rx)).value == 99 }'),
        ("inline_view", 'global a arr 3 byte\n'
                        'fn useit v view byte, body (fn int) = { v[0] = 42; body v.len }\n'
                        'fn main = { useit a { n => assert n == 3 }; assert a[0] == 42 }'),
        ("inline_fixed", 'fn each body (fn view int) = { var a = arr 3 int; body a; assert a[2] == 42 }\n'
                         'fn main = each { v => v[v.len - 1] = 42 }'),
        ("inline_bound", 'fn each body (fn view int) = { var a = buffer 3 int; push a 1; body a; assert a[0] == 42 }\n'
                         'fn main = each { v => v[v.len - 1] = 42 }'),
        ("inline_dyn", 'fn each body (fn view int) = { var a = buffer int; push a 1; body a; assert a[0] == 42 }\n'
                       'fn main = each { v => v[v.len - 1] = 42 }'),
        ("pick_let", 'fn main = { let tx, rx = channel cap Memory 1; try send tx (try memcreate 4096); '
                     'select { recv rx v => if let m = v then assert memsize m == 4096 } }'),
        ("pick_closed", 'fn main = { let tx, rx = channel cap Memory 1; drop tx; '
                        'select { recv rx v => if let _ = v then panic "unexpected" } }'),
        ("move_reader", 'fn main = { let tx, rx = channel rchan int 1; let out, input = channel int 1; '
                        'try send tx input; let moved = try recv rx; try send out 42; '
                        'assert try recv moved == 42 }'),
        ("move_writer", 'fn main = { let tx, rx = channel wchan int 1; let out, input = channel int 1; '
                        'try send tx out; let moved = try recv rx; try send moved 42; '
                        'assert try recv input == 42 }'),
        ("move_mem", 'fn main = { let tx, rx = channel cap Memory 1; let m = try memcreate 4096; '
                     'try send tx m; let other = try recv rx; assert memsize other == 4096 }'),
        ("loan_again", "fn main = { let tx, rx = channel cap Memory 1; let m = try memcreate 4096; "
                       "for _ in 0..5 { try send tx (lend m); let grant = try recv rx; drop grant; await m }; "
                       "assert memsize m == 4096 }"),
        ("loan_deep", "fn main = { let tx, rx = channel cap Memory 17; let m = try memcreate 4096; "
                      "assert !send tx (lend m); await m; try send tx m; "
                      "let grant = try recv rx; assert memsize grant == 4096 }"),
        ("loan_pair", "type Pair = rec x cap Memory, y cap Memory\n"
                      "fn main = { let tx, rx = channel Pair 1; let a = try memcreate 4096; let b = try memcreate 4096; "
                      "try send tx Pair { lend a, lend b }; { let _ = try recv rx }; "
                      "await b; await a; assert memsize a == memsize b }"),
        ("move_cell", 'fn run = exit 37\nfn main = { let tx, rx = channel cell 1; let job = try spawn cell run; '
                      'try send tx job; let result = try recv rx; assert try await result == 37 }'),
        ("move_handoff", 'fn give q wchan wchan int, port wchan int = { try send q port }\nfn main = { let tx, rx = channel wchan int; '
                         'let out, input = channel int; let sender = spawn coro give tx out; '
                         'let moved = try recv rx; try await sender; drop moved; '
                         'if let _ = recv input then panic "dangling" }'),
        ("receive_again", '{ let tx, rx = channel arr byte 2; try send tx (copy "ab"); try send tx (copy "x"); '
                          'var b = try recv rx; while b.len == 2 { b = try recv rx }; assert b[0] == 120 }'),
        ("channel_words", "const N int = 2\nfn main = { let tx, rx = channel int N; "
                          "try send tx 7; try send tx 42; yield (); assert (try recv rx) == 7; "
                          "if let n = recv rx then assert n == 42 else assert false }"),
        ("channel_bytes", '{ let tx, rx = channel arr byte 1; try send tx (copy "abc"); '
                          'let b = try recv rx; assert b.len == 3 && b[1] == 98 }'),
        ("byte_loop", '{ let tx, rx = channel arr byte 2; try send tx (copy "abc"); '
                      'try send tx (copy "xy"); drop tx; var total = 0; '
                      'for part in rx { total = total + part.len }; assert total == 5 }'),
        ("channel_loop", "{ for i in 0..4000 { let tx, rx = channel int 1; "
                         "try send tx i; assert (try recv rx) == i } }"),
        ("flat_channel", "type M = rec key byte, value u32\n"
                         "fn main = { let tx, rx = channel M 2; try send tx M { 1, 23 }; "
                         "try send tx M { 2, 19 }; drop tx; var total = 0; "
                         "for m in rx { total = total + int m.value }; assert total == 42 }"),
        ("child", Path("tests/compiler/child.g").read_text()),
        ("child_args", Path("tests/compiler/child_args.g").read_text()),
        ("child_words", "fn work a int, b byte, c u32, d bool = { assert a + int b + int c == 42 && d }\n"
                        "fn main = { let c = try spawn cell work 20 (byte 2) (u32 20) true; assert try await c == 0 }"),
        ("child_endpoints", "fn work rx rchan int, tx wchan int = { try send tx ((try recv rx) + 1) }\n"
                            "fn main = { let tx, rx = channel int 1; let out, replies = channel int; "
                            "let c = try spawn cell work rx out; try send tx 41; "
                            "assert try recv replies == 42; assert try await c == 0 }"),
        ("child_memory", "fn work m cap Memory = { let a = try map m; a[0] = 42 }\n"
                         "fn main = { let m = try memcreate 4096; let reader = clone m; let c = try spawn cell work m; "
                         "assert try await c == 0; let a = map slice byte reader; assert a[0] == 42 }"),
        ("task_buffers", "fn delay x int -> int = { var xs = buffer int; push xs x; yield (); xs[0] }\n"
                         "fn work x int -> int = { var xs = buffer int; push xs x; let y = delay 1; xs[0] + y }\n"
                         "fn main = { var xs = buffer int; push xs 7; let a = spawn coro work 18; "
                         "let b = spawn coro work 22; let x, y = await a, b; "
                         "assert (try x) + (try y) == 42 && xs[0] == 7 }"),
        ("task_contexts", "fn work n int -> int = { var a = buffer int; push a n; yield (); a[0] }\n"
                          "fn helper n int -> int = { var b = buffer int; push b n; let out = work 1; b[0] + out }\n"
                          "fn main = { let a = spawn coro work 19; let b = spawn coro helper 22; let direct = work 1; "
                          "let x, y = await a, b; assert (try x) + (try y) == 42 && direct == 1 }"),
        ("task_reuse", "fn work n int = { var xs = buffer int; for i in 0..2048 { push xs (n + i) }; "
                       "yield (); assert xs[0] == n && xs[2047] == n + 2047 }\n"
                       "fn main = { for i in 0..100 { let task = spawn coro work i; try await task } }"),
        ("task_frames", Path("tests/compiler/task_frames.g").read_text()),
        ("nested_drop", Path("tests/compiler/nested_drop.g").read_text()),
        ("stack_sizes", Path("tests/compiler/stack_sizes.g").read_text()),
        ("task_wide", "type Wide = rec data arr 17 int\n"
                      "fn run a arr 2 int -> Wide = { var r = Wide { }; r.data[16] = a[1]; r }\n"
                      "fn main = { var a = arr 2 int; a[1] = 42; let t = spawn coro run a; "
                      "a[1] = 7; yield (); let r = try await t; assert r.data[16] == 42 }"),
        ("task_capture", "type Sum = rec n int, tag byte\n"
                         "fn change xs view int -> int = { xs[0] = 9; 20 }\n"
                         "fn run label str, a arr 2 int, n int -> Sum = Sum { a[0] + n + label.len, 7 }\n"
                         'fn main = { var a = arr 2 int; a[0] = 20; let t = spawn coro run "hi" a '
                         "(change a); let r = try await t; assert r.n == 42 && r.tag == 7 && a[0] == 9 }"),
        ("select_bool", "{ let tx, rx = channel bool 1; select { send tx true ok => try ok }; "
                        "select { recv rx v => assert try v } }"),
        ("select_fixed", "type R = rec n int\nfn main = { let tx, rx = channel R 1; let r = R { 42 }; "
                         "select { send tx r ok => try ok }; select { recv rx v => assert (try v).n == 42 } }"),
        ("select_words", Path("tests/compiler/words.g").read_text()),
        ("select_nested", "{ let a, b = channel int 1; let c, d = channel int 1; try send a 42; "
                          "select { send c (select { recv b x => try x; default => 0 }) ok => try ok }; "
                          "assert try recv d == 42 }"),
        ("select_cell", "fn worker = exit 42\n"
                        "fn main = { let c = try spawn cell worker; select { await c v => assert try v == 42 } }"),
        ("build_blocks", Path("lang/test/build_blocks.g").read_text()),
        ("outline", "global n int\nfn call f (fn) = { f () }\nfn main = { var x = 5; " +
                    outlined * 33 + "call { x = x + 1 }; assert x == 6; assert n == 1155 }"),
        ("local_tuple", 'fn pair body (fn -> int) -> int, arr 2 int = { var a = arr 2 int; a[0] = body (); return 7, a }\n'
                        'fn outer -> int, bool = { let x, y = pair { 42 }; x, y[0] == 42 }\n'
                        'fn main = { let n, ok = outer (); assert n == 7 && ok }'),
        ("memio", 'fn main = { let m = try memcreate 4096; assert memwrite m 4 "abc"; var a = arr 3 byte; '
                  'assert memread m 4 a; assert a[1] == 98; assert memsize m == 4096 }'),
        ("memio_part", 'type B = rec m cap Memory\n'
                       'fn main = { let b = B { try memcreate 4096 }; var a = buffer 2 byte; push a 42; '
                       'assert memwrite b.m 100 a; push a 0; assert memread b.m 100 a[1..2]; assert a[1] == 42 }'),
        ("memio_dyn", 'fn main = { let m = try memcreate 4096; var a = buffer byte; push a 42; assert memwrite m 0 a; '
                      'a[0] = 0; assert memread m 0 a; assert a[0] == 42 }'),
        ("records", 'fn main = { let key = sha256 "probe"; var dst = arr 3 byte; '
                    'if recordread key 64 dst == -66 then { assert recordstage 67 == 0; '
                    'assert recordwrite 64 "abc" == 0; assert recordfinish key >= 0; print "staged\\n"; return }; '
                    'assert recordread key 64 dst == 67 && dst[0] == 97; let code, digest = recordhash key 64 3; '
                    'assert code >= 0 && digest[0] == 186; let size, grant = recordgrant key; '
                    'if let space = grant then { let status, bytes = recordmap space size; '
                    'assert status == 0 && bytes.len == 3 && bytes[2] == 99 } else panic "missing"; print "mapped\\n" }'),
        ("sel_name", 'fn main = { let tx, rx = channel arr byte 1; let a = copy "abc"; '
                     'select { send tx a ok => assert ok }; let b = try recv rx; assert b[0] == 97 }'),
        ("sel_optname", 'fn main = { let tx, rx = channel arr byte 1; let active = Some tx; let a = copy "abc"; '
                        'select { send active a ok => assert ok }; let b = try recv rx; assert b[0] == 97 }'),
        ("sel_later", 'fn main = { let tx, rx = channel arr byte 1; let other, wait = channel int; var a = copy "abc"; '
                      'select { send tx a ok => assert ok; send other { a[0] = 9; 42 } _ => panic "sent" }; '
                      'let b = try recv rx; assert b[0] == 97 && a[0] == 9; drop wait }'),
        ("sel_block", 'fn main = { let tx, rx = channel arr byte 1; let a = copy "abc"; '
                      'select { send tx { a } ok => assert ok }; let b = try recv rx; assert b[0] == 97 }'),
        ("split_raw_return", 'fn msg -> arr byte = copy "ok"\n'
                             'fn main p cap Mailbox = { let tx, rx = std.mailbox.split arr byte p; let _ = try recv rx; '
                             'let _ = try recv rx; let m = try memcreate 4096; try sendraw tx (msg ()) (Some m); '
                             'let last = try recv rx; assert last.len == 8 && last[4] == 42 }'),
        ("nested_mail", 'type A = rec m opt cap Memory\n'
                        'type B = rec n int, a A\n'
                        'fn main = { let tx, rx = channel B 1; try send tx B { 7, A { Some (try memcreate 4096) } }; '
                        'var b = try recv rx; assert b.n == 7; assert b.a.m }'),
        ("nested_chan", 'type A = rec tx opt wchan int\n'
                        'type B = rec n int, a A\n'
                        'fn main = { let tx, rx = channel B 1; let first, second = channel int 1; '
                        'try send tx B { 7, A { Some first } }; var b = try recv rx; assert b.n == 7; drop b; '
                        'if let _ = recv second then panic "leak" }'),
        ("opt_chan_arg", 'fn pass p opt wchan int = { if let tx = p then try send tx 42 }\n'
                         'fn main = { let tx, rx = channel int 1; let p = Some tx; pass p; assert try recv rx == 42; '
                         'if let _ = recv rx then panic "open" }'),
        ("opt_chan_drop", 'fn close p opt wchan int = { assert p }\n'
                          'fn main = { let tx, rx = channel int 1; close (Some tx); if let _ = recv rx then panic "open" }'),
        ("opt_array_chan", 'fn main = { var a = arr 1 opt wchan int; let tx, rx = channel int 1; a[0] = Some tx; '
                           'if let t = a[0] then try send t 42; assert try recv rx == 42; '
                           'if let _ = recv rx then panic "leak" }'),
        ("child_fixed", 'fn work a arr 16 byte = { assert a[4] == 42 }\n'
                        'fn main = { var a = arr 16 byte; a[4] = 42; let c = try spawn cell work a; '
                        'assert try await c == 0 }'),
        ("child_value", 'type Msg = rec a int, b int\n'
                        'fn change m ref Msg -> int = { m.a = 0; 12 }\n'
                        'fn work x Msg, c int = { assert x.a + x.b + c == 42 }\n'
                        'fn main = { var m = Msg { 10, 20 }; let c = try spawn cell work m (change m); '
                        'assert try await c == 0 }'),
        ("child_grant", 'type Session = rec tx opt wchan int, busy bool\n'
                        'fn work x Session, n int = { assert !x.busy; var copyx = x; '
                        'if let tx = copyx.tx then try send tx n }\n'
                        'fn main = { let tx, rx = channel int 1; let s = Session { Some tx, false }; '
                        'let c = try spawn cell work s 42; assert try recv rx == 42; assert try await c == 0 }'),
        ("try_channel", 'fn main = { let tx, rx = channel int 1; let active = Some tx; try send (try active) 42; '
                        'assert try recv rx == 42 }'),
        ("try_gate", 'fn main = { let tx, rx = channel arr byte 1; let active = Some rx; try send tx (copy "hi"); '
                     'let a = try recv (try active); assert a[1] == 105 }'),
        ("select_owner", 'type M = rec tx opt wchan int\n'
                         'fn main = { let tx, rx = channel M 1; let out, inbox = channel int 1; '
                         'try send tx M { Some out }; var got = select { recv rx v => try v; default => panic "missing" }; '
                         'if let ch = got.tx then try send ch 42; assert try recv inbox == 42; '
                         'if let _ = recv inbox then panic "open" }'),
        ("opt_offer", 'type M = rec tx wchan int\n'
                      'fn main = { let tx, rx = channel M 1; let active = Some tx; let out, inbox = channel int 1; '
                      'select { send active M { out } ok => assert ok }; let got = try recv rx; try send got.tx 42; '
                      'assert try recv inbox == 42 }'),
        ("opt_offer_name", 'type M = rec tx wchan int\n'
                           'fn main = { let tx, rx = channel M 1; let active = Some tx; let out, inbox = channel int 1; '
                           'let m = M { out }; select { send active m ok => assert ok }; let got = try recv rx; '
                           'try send got.tx 42; assert try recv inbox == 42 }'),
        ("opt_offer_skip", 'type M = rec tx wchan int\n'
                           'fn disable -> opt wchan M = None\n'
                           'fn main = { let active = disable (); let out, inbox = channel int 1; var ran = false; '
                           'select { send active { ran = true; M { out } } _ => panic "sent"; default => assert !ran }; '
                           'drop inbox }'),
        ("opt_offer_end", 'fn main = { let tx, rx = channel wchan int 1; let active = Some tx; '
                          'let out, inbox = channel int 1; select { send active out ok => assert ok }; '
                          'let got = try recv rx; try send got 42; assert try recv inbox == 42 }'),
        ("tail_assign", 'type R = rec a arr byte\n'
                        'fn set r ref R, b arr byte = { r.a = b }\n'
                        'fn main = { var r = R { copy "a" }; var a = copy "abc"; set r a; a[0] = 1; '
                        'assert r.a.len == 3 && r.a[0] == 97 }'),
        ("recv_blank", 'type Msg = rec a int, gift opt cap Memory\n'
                       'fn main = { let tx, rx = channel Msg 1; let m = try memcreate 4096; '
                       'try send tx Msg { 1, Some m }; let _ = recv rx }'),
        ("assign_view", 'type R = rec a view byte\n'
                        'fn main = { var a = copy "abc"; var r = R { a }; r.a = a; r.a[2] = 42; '
                        'assert r.a.len == 3 && a[2] == 42 }'),
        ("assign_slice", 'type R = rec a str\n'
                         'fn main = { var a = copy "abc"; var r = R { }; r.a = a; assert r.a.len == 3 && r.a[2] == 99 }'),
        ("bound_rows", 'global a buffer 3 buffer 4 byte\n'
                       'fn main = { var b = buffer 4 byte; push b 42; push a b; '
                       'assert a.len == 1 && a[0].len == 1 && a[0][0] == 42 }'),
        ("array_option", 'global options arr 3 opt u32\n'
                         'fn main = { options[1] = Some (u32 42); assert try options[1] == u32 42; options[1] = None; '
                         'if options[1] then panic "present" }'),
        ("ref_table", 'type Row = rec id int\n'
                      'global rows arr 4 Row\n'
                      'fn get i int -> ref Row = { let r = ref rows[i]; r }\n'
                      'fn main = { let x = get 1; x.id = 42; assert rows[1].id == 42 && (get 1).id == 42 }'),
        ("ref_word", 'global rows arr 4 int\n'
                     'fn get i int -> ref int = ref rows[i]\nfn main = { let x = get 1; x = 42; assert rows[1] == 42 }'),
        ("window_task", 'type Ring = rec owner cap Memory, bytes view byte in owner\n'
                        'type Window = rec ring opt Ring\n'
                        'fn work win Window = { var w = win; '
                        'if let r = w.ring then assert r.bytes[0] == 42 else panic "lost" }\n'
                        'fn main = { let m = try memcreate 4096; let bytes = try map m; bytes[0] = 42; '
                        'let w = Window { Some Ring { m, bytes } }; let t = spawn coro work w; assert await t }'),
        ("task_options", 'type R = rec answer wchan int\n'
                         'fn work r opt R, a opt rchan int = { let tx = try r; let rx = try a; '
                         'try send tx.answer (try recv rx) }\n'
                         'fn main = { let tx, rx = channel int; let ans, reply = channel int; '
                         'let t = spawn coro work (Some R { ans }) (Some rx); try send tx 42; assert try recv reply == 42; '
                         'assert await t }'),
        ("task_option_local", 'type R = rec answer wchan int\n'
                              'fn work r opt R, a opt rchan int = { let tx = try r; let rx = try a; '
                              'try send tx.answer (try recv rx) }\n'
                              'fn main = { let tx, rx = channel int; let ans, reply = channel int; let input = Some rx; '
                              'let t = spawn coro work (Some R { ans }) input; try send tx 42; assert try recv reply == 42; '
                              'assert await t }'),
        ("global_present", 'global pending opt wchan int\n'
                           'fn enabled -> bool = if pending then true else false\n'
                           'fn main = { assert !enabled (); let tx, rx = channel int; pending = Some tx; assert enabled (); '
                           'pending = None; if let _ = recv rx then panic "open" }'),
        ("replace_array", 'fn main = { var a = copy "abc"; a = copy a[1..3]; assert a.len == 2 && a[0] == 98 && a[1] == 99; '
                          'a = copy "x"; assert a[0] == 120 }'),
        ("select_limit", "fn main = { let tx, rx = channel int 1; try send tx 42; select {\n"
                         + "recv rx msg => assert try msg == 42\n" * 32 + "} }"),
        ("deep_grants", 'type Boot = rec id int, m opt cap Memory\n'
                        'fn main = { let tx, rx = channel Boot 17; let m = try memcreate 4096; '
                        'try send tx Boot { 42, Some m }; let b = try recv rx; assert b.id == 42; assert b.m }'),
        ("owner_ref", 'type R = rec out opt wchan int\n'
                      'fn clear r ref R, i int = { assert i == 1; r.out = None }\n'
                      'fn main = { var a = arr 3 R; let tx, rx = channel int; a[1] = R { Some tx }; clear (ref a[1]) 1; '
                      'if let _ = recv rx then panic "open" }'),
        ("take_option", 'type Box = rec m opt cap Memory\n'
                        'fn take value ref Box -> opt cap Memory = { let old = value.m; value.m = None; old }\n'
                        'fn main = { let m = try memcreate 4096; var b = Box { Some m }; let x = try take b; '
                        'let a = try map x; a[0] = 42; assert a[0] == 42; if b.m then panic "not moved" }'),
        ("pass_option", 'fn pass m opt cap Memory -> opt cap Memory = { return m }\n'
                        'fn main = { let m = try pass (Some (try memcreate 4096)); let a = try map m; a[0] = 42; '
                        'assert a[0] == 42 }'),
        ("selected_option", 'type Answer = rec id int\n'
                            'fn main = { let tx, rx = channel Answer 1; try send tx Answer { 42 }; '
                            'let answer = select { recv rx receipt => receipt }; assert (try answer).id == 42 }'),
        ("choice_buffer", 'fn build -> buffer byte = { var b = buffer byte; push b 42; b }\n'
                          'fn check empty bool = { let a = if empty then buffer byte else build (); let b = build (); '
                          'assert b[0] == 42; if empty then assert a.len == 0 else assert a[0] == 42 }\n'
                          'fn main = { check true; check false }'),
        ("choice_array", 'fn make s str -> arr byte = copy s\n'
                         'fn check choose bool = { let a = if choose then make "a" else make "bc"; let b = make "def"; '
                         'assert b.len == 3; if choose then assert a[0] == 97 else assert a[1] == 99 }\n'
                         'fn main = { check true; check false }'),
        ("choice_name", 'fn check useit bool = { var a = buffer byte; push a 42; '
                        'let b = if useit then a else buffer byte; trim a; '
                        'if useit then assert b[0] == 42 else assert b.len == 0 }\nfn main = { check true; check false }'),
        ("copied_argument", 'fn change a view byte -> byte = { a[0] = 99; 99 }\n'
                            'fn check a str, c byte = { assert a[0] == 42 && c == 99 }\n'
                            'fn main = { var a = arr 1 byte; a[0] = 42; check (copy a[0..1]) (change a) }'),
        ("return_bytes", 'fn pair s str -> int, arr byte = s.len, copy s\n'
                         'fn main = { let n, s = pair "ab"; let m, t = pair "cd"; '
                         'assert n == 2 && m == 2 && s[0] == 97 && t[1] == 100 }'),
        ("return_buffer", 'fn pair s byte -> buffer byte, int = { var b = buffer byte; push b s; b, 42 }\n'
                          'fn main = { var a, n = pair 1; let b, m = pair 2; push a 3; '
                          'assert a[0] == 1 && a[1] == 3 && b[0] == 2 && n == m }'),
        ("loop_field", 'type Input = rec rx rchan int\n'
                       'fn sum c ref Input -> int = { var s = 0; for n in c.rx { s = s + n }; s }\n'
                       'fn main = { let tx, rx = channel int 2; try send tx 41; try send tx 1; drop tx; '
                       'var c = Input { rx }; assert sum c == 42 }'),
        ("task_array", 'fn child a arr byte = { assert a.len == 2 && a[0] == 97 }\n'
                       'fn main = { var a = copy "ab"; let task = spawn coro child a; a[0] = 120; assert await task }'),
        ("task_pair", 'fn child a arr byte, c byte, b arr byte = { assert a[0] == 97 && c == 42 && b[1] == 100 }\n'
                      'fn main = { let t = spawn coro child (copy "ab") 42 (copy "cd"); assert await t }'),
        ("borrow_bound", 'global word buffer 8 byte\n'
                         'fn text -> str = word\n'
                         'fn check s str = { assert s.len == 1 && s[0] == 42 }\n'
                         'fn show b ref buffer 8 byte = check b\nfn main = { push word 42; show word; check (text ()) }'),
        ("view_strings", 'fn useall names view str -> int = { names[1] = "abc"; var n = 0; '
                         'for name in names { n = n + name.len }; n }\n'
                         'fn main = { var names = arr 2 str; names[0] = "x"; assert useall names == 4 && names[1][2] == 99 }'),
        ("stored_strings", 'fn main = { var a = arr 2 str; var b = copy "abcdef0123456789abcd"; a[0] = b[0..b.len]; '
                           'b[1] = 99; assert a[0][1] == 98 }'),
        ("task_replace", 'type Queue = rec worker opt task int\n'
                         'fn sendone tx wchan int -> int = { var b = buffer byte; push b 42; try send tx (int b[0]); 0 }\n'
                         'fn main = { var q = Queue { }; let tx, rx = channel int; '
                         'for _ in 0..96 { q.worker = Some (spawn coro sendone (clone tx)); assert try recv rx == 42 } }'),
        ("option_retire", 'type R = rec n int, reply opt wchan int\nglobal x opt R\n'
                          'fn main = { let tx, rx = channel int; x = Some R { 1, Some tx }; x = Some R { 2, None }; '
                          'if let _ = recv rx then panic "open" }'),
        ("record_retire", 'type R = rec reply opt wchan int\n'
                          'type State = rec r R\n'
                          'fn main = { let tx, rx = channel int; var s = State { R { Some tx } }; s.r = R { }; '
                          'if let _ = recv rx then panic "open" }'),
        ("offer_loop", forward + ' 1; select { send tx2 v _ => {} }' + closed),
        ("offer_default", forward + '; select { send tx2 v _ => panic "sent"; default => {} }' + closed),
        ("offer_enabled", forward + '; let target = Some tx2; '
                          'select { send target v _ => panic "sent"; default => {} }' + closed),
        ("discard_loop", 'fn main = { let tx, rx = channel opt wchan int 1; let out, input = channel int 1; '
                         'try send tx (Some out); drop tx; for _ in rx { }; '
                         'select { recv input _ => {}; default => panic "open" } }'),
        ("discard_select", 'fn main = { let tx, rx = channel opt wchan int 1; let out, input = channel int 1; '
                           'try send tx (Some out); drop tx; select { recv rx _ => {} }; '
                           'select { recv input _ => {}; default => panic "open" } }'),
        ("message_byte", 'type Flag = enum#byte First#2 | Last#255\n'
                         'type Request = rec id int, mode Flag, reply wchan int\n'
                         'fn main = { let tx, rx = channel Request 1; let out, answer = channel int 1; '
                         'try send tx Request { 42, Last, out }; let r = try recv rx; assert r.mode == Last; '
                         'try send r.reply r.id; assert try recv answer == 42 }'),
        ("optional_cell", 'type R = rec ok bool, child opt cell\n'
                          'fn main = { let tx, rx = channel R 1; try send tx R { true, None }; let r = try recv rx; '
                          'assert r.ok }'),
        ("try_port", 'type R = rec tx opt wchan int\n'
                     'fn main = { let tx, rx = channel int 1; var r = R { Some tx }; try send (try r.tx) 42; '
                     'assert try recv rx == 42; try send (try r.tx) 1; assert try recv rx == 1 }'),
        ("packed_for", 'type Reply = rec data str, out wchan int\n'
                       'fn main = { let tx, rx = channel Reply 2; let out, input = channel int 2; '
                       'try send tx Reply { "abc", clone out }; try send tx Reply { "d", out }; drop tx; '
                       'for r in rx { try send r.out r.data.len }; assert try recv input == 3 && try recv input == 1; '
                       'if let _ = recv input then panic "open" }'),
        ("large_fixed", 'type Frame = rec data arr 4096 byte\n'
                        'fn main = { let tx, rx = channel Frame 1; var f = Frame { }; f.data[4095] = 42; try send tx f; '
                        'let v = try recv rx; assert v.data[4095] == 42 }'),
        ("rows_replace", 'type R = rec title str\n'
                         'fn rows src view R, dst ref buffer R = { var next = buffer R; push next src[0]; dst = next }\n'
                         'fn main = { var a = buffer R; push a R { "abc" }; var b = buffer R; rows a b; trim a; '
                         'assert b[0].title[2] == 99 }'),
        ("held_copyref", 'type R = rec title str\n'
                         'type Box = rec a arr 2 R\n'
                         'fn save b ref Box, x ref R = { b.a[1] = copy x }\n'
                         'fn main = { var b = Box { }; var x = R { "abc" }; save b x; assert b.a[1].title[2] == 99 }'),
        ("port_arg", 'type R = rec tx opt wchan int\n'
                     'fn put port opt wchan int = { if let p = port then try send p 42 }\n'
                     'fn main = { let tx, rx = channel int 1; var r = R { Some tx }; put r.tx; '
                     'assert try recv rx == 42; if let _ = recv rx then panic "open" }'),
        ("port_store", 'type R = rec port opt wchan int\n'
                       'fn main = { let tx, rx = channel int 1; let p = Some tx; var r = R { }; r.port = p; '
                       'try send (try r.port) 42; assert try recv rx == 42 }'),
        ("task_drop", 'fn work out wchan int -> int = { let _ = send out 42; 0 }\n'
                      'fn main = { let tx, rx = channel int; let worker = Some (spawn coro work tx); yield (); drop worker; '
                      'if let _ = recv rx then panic "leak" }'),
        ("let_option", 'fn main = { let tx, rx = channel int 1; let a = Some tx; let b = a; '
                       'if let port = b then try send port 42; assert try recv rx == 42 }'),
        ("task_tag", 'type Set = rec slots arr 2 opt task int\n'
                     'fn work out wchan int -> int = { try send out 42; 0 }\n'
                     'fn main = { let tx, rx = channel int; var q = Set { }; q.slots[0] = Some (spawn coro work tx); '
                     'if q.slots[0] then { if q.slots[0] then assert try recv rx == 42 else panic "gone" } else panic "missing"; q.slots[0] = None }'),
        ("each_row", 'type R = rec text str\n'
                     'fn collect rows view R -> int = { var kept = buffer R; for r in rows { push kept r }; '
                     'kept[0].text.len }\n'
                     'fn main = { var src = buffer R; push src R { "abcdefghijklmnopqrstuvwx" }; '
                     'assert collect src == 24 }'),
        ("enum_encode", 'type Op = enum#byte A#1 | B#2\nfn main = { let buf = encode A; assert buf[0] == 1 }'),
        ("enum_wire_tags", 'type Op = enum#u16 A#1 | B#260\n'
                           'fn main = { let buf = encode B; let op = try decode Op buf; assert op == B; '
                           'if decode Op "xx" then panic "bad" }'),
        ("mem_local", 'fn main = { let m = memcreate 4096; '
                      'if let p = m then assert memsize p == 4096 else panic "no memory" }'),
        ("tail_reset", 'type Stage = rec start int, bytes buffer byte\n'
                       'fn clear s ref Stage = { s.bytes = buffer byte }\n'
                       'fn main = { var s = Stage { start = 1 }; push s.bytes 42; clear s; '
                       'assert s.start == 1 && s.bytes.len == 0 }'),
        ("trim_after_push", 'fn main = { var a = buffer 8 byte; push a 42; var b = buffer 8 byte; push b a[0]; '
                            'let s = copy a[0..1]; trim a; assert b[0] == 42 && s[0] == 42 }'),
        ("child_store", 'fn idle = exit 0\n'
                        'fn stage = { assert recordstage 16 == 0; exit 0 }\n'
                        'fn worker = stage ()\n'
                        'fn main = { let p = try spawn cell idle; assert try await p == 0; '
                        'let w = try spawn cell worker "data"; assert try await w == 0 }'),
        ("identity_copy", 'fn main = { var b = arr 16 byte; std.blit b (std.instance.identity ()); '
                          'let id = std.instance.identity (); assert b[15] == id[15] }'),
        ("inline_ref", "fn apply x ref int, f (fn -> int) = { x = f () }\n"
                       "fn main = { var a = 4; apply a { 7 }; assert a == 7 }"),
        ("inline_return", "fn apply f (fn int -> int) -> int = { let y = f 3; if y == 4 then return 42; y }\n"
                          "fn main = { assert apply { if it == 3 then return 4; 0 } == 42 }"),
        ("inline_twice", "fn two a (fn -> int) -> int = a () + a ()\n"
                         "fn main = { var a = 4; assert two { a = a + 1; a } == 11 }"),
        ("build_names", Path("lang/test/build_names.g").read_text()),
        ("build_select", Path("lang/test/build_select.g").read_text()),
        ("build_until", Path("lang/test/build_until.g").read_text()),
        ("build_co", Path("lang/test/build_co.g").read_text()),
        ("build_chan", Path("lang/test/build_chan.g").read_text()),
        ("build_co_tags", Path("lang/test/build_co_tags.g").read_text()),
        ("await_again", "fn worker -> int = 42\nfn main = { let t = spawn coro worker; "
                        "assert try await t == 42; if await t then assert false }"),
        ("drain", "{ let tx, rx = channel int 2; try send tx 7; try send tx 8; drop tx; "
                  "var total = 0; for n in rx { total = total + n }; assert total == 15 }"),
        ("channel_closed", "{ let tx, rx = channel int; drop tx; let _ = try recv rx }"),
        ("route", "type Request = rec value int, reply wchan int\n"
                  "type Pair = rec remote wchan int, local wchan int\n"
                  "fn relay sink wchan Request, p Pair = { try send p.local 19; "
                  "try send sink Request { 23, clone p.remote } }\n"
                  "fn main sink wchan Request = { let a, ar = channel int 1; let b, br = channel int 1; "
                  "relay sink Pair { a, b }; assert (try recv ar) + (try recv br) == 42 }"),
        ("reply", "type Request = rec value int, reply wchan int\n"
                  "fn main input rchan Request = { for r in input { try send r.reply r.value; break } }"),
        ("sender", "fn main p wchan int = { drop p }"),
        ("receiver", "fn main p rchan int = { let i = 1; assert i == 1 }"),
        ("mailbox", "global v int = 42\nfn main p cap Mailbox = { if v == 42 then return; assert false }"),
        ("split_return", "fn main p cap Mailbox = { let tx, rx = std.mailbox.split arr byte p; "
                         "drop tx; if true then return; drop rx }"),
        ("split_scope", "fn main p cap Mailbox = { { let _, rx = std.mailbox.split int p; drop rx }; assert true }"),
        ("split_assign", "fn main p cap Mailbox = { var tx, rx = std.mailbox.split int p; tx = tx; drop tx; drop rx }"),
        ("split_branch", "fn main p cap Mailbox = { let tx, rx = std.mailbox.split int p; "
                         "if true then drop tx else drop rx }"),
        # The index runs first. The base loops need no phis for these writes.
        ("indexwrites", "{" + first + 'let _ = ({ ' + loops + ' "a" })[{' + writes + "0 }] }"),
        ("indexloop", f"{{ var n = 0; let _ = {base}[{index}] }}"),
        ("lowloop", f"{{ var n = 0; let _ = {base}[{index}..1] }}"),
        ("highloop", f"{{ var n = 0; let _ = {base}[0..{index}] }}"),
        ("output", r'{ write "direct\n"; let s = "again\n"; write s }'),
        ("tuple", "fn pair x int -> byte, int, bool, f32 = { if x == 0 then return 1, 2, false, 0.5; 3, x, true, 1.5 }\n"
                  "fn main = { let a, b, c, d = pair 42; assert a == 3 && b == 42 && c && d == 1.5; "
                  "let _, n, ok, _ = pair 0; assert n == 2 && !ok }"),
        ("view_field", "type Row = rec n int, v view byte\n"
                       "fn main = { var a = arr 3 byte; var r = Row { 9, a }; let other = r; "
                       "r.v = a[1..2]; r.v[0] = 42; assert r.v.len == 1 && other.v.len == 3 && "
                       "other.v[1] == 42 && a[1] == 42 && r.n == 9 }"),
        ("view_field_buffer", "type Row = rec v view int, n byte\n"
                              "fn get r Row -> int = r.v[0] + int r.n\n"
                              "fn main = { var a = buffer int; push a 40; let r = Row { n = 2, v = a }; "
                              "assert r.v.len == 1 && get r == 42 }"),
        ("view_field_sources", "type Row = rec v view byte\ntype Store = rec a arr 2 byte\nglobal a arr 3 byte\n"
                               "fn main = { var b = Store { }; var r = Row { a }; r.v[1] = 42; "
                               "r.v = b.a; r.v[0] = 7; assert a[1] == 42 && b.a[0] == 7 && r.v.len == 2 }"),
        ("view_field_ref", "type Row = rec v view byte\n"
                           "fn set b ref buffer byte = { var r = Row { b }; r.v[0] = 9; r.v = b; assert b[0] == 9 }\n"
                           "fn main = { var b = buffer byte; push b 1; set b; assert b[0] == 9 }"),
        ("source_digest", "type Row = rec n int\nfn draft = { missing () }\n"
                          "fn get -> arr 32 byte = sourceof draft\n"
                          "fn main = { let a = get (); let b = sourceof Row; var different = false; "
                          "for i in 0..32 { assert a[i] == (sourceof draft)[i]; "
                          "if a[i] != b[i] then different = true }; assert different }"),
        ("held_array", "type Row = rec label str, n int\ntype T = rec slots arr 4 Row, n int\n"
                       'fn main = { var t = T { }; let row = Row { "abc", 1 }; t.slots[1] = row; '
                       'let saved = t.slots[1]; t.slots[1].n = 7; t.slots[1].label = "def"; '
                       'assert saved.n == 1 && saved.label[0] == 97 && t.slots[1].label[0] == 100 }'),
        ("nested_slices", "type Row = rec bytes str, n int\ntype Table = rec row Row, extra str\n"
                          "type Sheet = rec head str, x Table, y Table, tail int\n"
                          'fn main = { let s = Sheet { "h", Table { Row { "123", 1 }, "a" }, '
                          'Table { Row { "456", 2 }, "b" }, 7 }; assert s.x.row.n == 1 && s.y.extra[0] == 98 '
                          '&& s.y.row.bytes[0] == 52 && s.tail == 7 }'),
        ("nested_replace", "type Row = rec bytes str, n int\ntype Table = rec row Row, extra str\n"
                           "type Top = rec t Table, c str\n"
                           'fn main = { var x = Top { }; x.t = Table { Row { "abc", 8 }, "hi" }; '
                           'assert x.t.row.n == 8 }'),
        ("nested_order", "type Row = rec bytes str, n int\ntype T = rec a Row, b int\n"
                         "global counter int\nfn inc -> int = { counter = counter + 1; counter }\n"
                         'fn main = { let s = T { Row { "123", inc () }, inc () }; '
                         'assert s.a.n == 2 && s.b == 1 }'),
        ("record_pending", "type Table = rec pending ref buffer int, items buffer int\n"
                           "fn check t ref Table = { var sum = 0; for i in t.pending { sum = sum + i }; "
                           "assert sum == 7; push t.pending 8 }\n"
                           "fn main = { var xs = buffer int; push xs 7; var t = Table { pending = ref xs }; "
                           "check t; assert t.pending.len == 2 }"),
        ("view_nested", "type Row = rec v view byte\ntype Table = rec r Row\n"
                        "fn main = { var a = arr 2 byte; var t = Table { Row { a } }; "
                        "t.r.v[0] = 9; assert a[0] == 9 }"),
        ("tuple_string", 'fn compile ok bool -> int, str = { if ok then return 42, ""; 0, "error" }\n'
                         'fn main = { let n, why = compile true; assert n == 42 && why.len == 0; '
                         'let _, err = compile false; assert err.len == 5 && err[0] == 101 }'),
        ("tuple_strings", 'fn split text str -> str, str = text[0..1], text[1..text.len]\n'
                          'fn main = { let a, b = split "ABC"; assert a[0] == 65 && b.len == 2 && b[1] == 67 }'),
        ("slice_records", "type Row = rec k byte, x int\n"
                          "fn sum xs slice Row -> int = { var n = 0; for r in xs { n = n + r.x }; n }\n"
                          "fn set xs view Row = { xs[0] = xs[1] }\n"
                          "fn main = { var a = buffer 2 Row; push a (Row { }); push a (Row { 1, 21 }); "
                          "set a; assert sum a == 42 }"),
        ("copy_records", "type Row = rec k byte, x int\n"
                         "fn work xs slice Row -> int = { var a = copy xs; a[0].x = 0; xs[0].x }\n"
                         "fn main = { var a = buffer Row; push a (Row { 1, 42 }); assert work a == 42 }"),
        ("matrix_view", "fn set xs view arr 2 int = { xs[1][0] = 42 }\n"
                        "fn main = { var a = arr 2 arr 2 int; set a; assert a[1][0] == 42 }"),
        ("matrix_push", "{ var a = buffer arr 2 int; var b = arr 2 int; b[1] = 42; push a b; b[1] = 0; "
                        "var n = 0; for row in a { n = n + row[1] }; assert n == 42 }"),
        ("tuple_record", "type Pair = rec x i8, y i32\n"
                         "fn pack a i8, b i32, c byte -> Pair, byte = Pair { a, b }, c\n"
                         "fn main = { let p, n = pack 9 (-300) 255; assert p.x == 9 && p.y == -300 && n == 255 }"),
        ("tuple_snapshot", "type Row = rec k byte, x int\n"
                           "fn main = { var r = Row { 1, 42 }; let v, n = { r, { r.x = 3; r.x } }; "
                           "assert v.x == 42 && n == 3 }"),
        ("tuple_bound", "fn work -> buffer 2 byte, byte = { var a = buffer 2 byte; push a 42; a, 2 }\n"
                        "fn main = { let a, n = work (); assert a[0] == 42 && n == 2 }"),
        ("tuple_record_relay", "type Row = rec k byte, x int\n"
                               "fn pair a view int -> Row, view int = Row { 1, 42 }, a\n"
                               "fn relay a view int -> Row, slice int = pair a\n"
                               "fn main = { var a = arr 2 int; a[0] = 42; let r, v = relay a; assert r.x == v[0] }"),
        ("tuple_view", "fn part a view int -> byte, view int, int = 7, a[1..a.len], a.len\n"
                       "fn main = { var a = arr 3 int; let n, v, length = part a; v[1] = 42; "
                       "assert n == 7 && length == 3 && v.len == 2 && a[2] == 42 }"),
        ("tuple_ref", "fn pair a ref arr 2 byte -> str, int = a, 2\n"
                      "fn main = { var a = arr 2 byte; a[1] = 42; let s, n = pair a; assert s.len == n && s[1] == 42 }"),
        ("tuple_inner", 'fn pair -> int, str = { let a, b = { 40, 2 }; a + b, "ok" }\n'
                        'fn main = { let n, s = pair (); assert n == 42 && s.len == 2 }'),
        ("tuple_join", 'fn pair a view byte -> view byte, int = a, 2\n'
                       'fn main = { var a = arr 2 byte; a[1] = 42; '
                       'let s, n = if true then { ref a, 2 } else { "abc", 3 }; '
                       'let t, m = match n { 2 => pair a; _ => { "abc", 3 } }; '
                       'assert s.len == n && t.len == m && s[1] == 42 && t[1] == 42 }'),
        ("tuple_if", "fn pair a ref arr 2 byte, ok bool -> str, int = if ok then { a, 2 } else { a, 3 }\n"
                     "fn main = { var a = arr 2 byte; let s, n = pair a true; assert s.len == n }"),
        ("tuple_match", "global a arr 2 byte\nfn pair x int -> view byte, int = "
                        "match x { 1 => { a, 0 }; _ => { a, 1 } }\n"
                        "fn main = { let s, n = pair 2; s[n] = 42; assert a[1] == 42 }"),
        ("interrupted_strings", "fn f a buffer str, n int = { assert a.len == n }\n"
                                "fn main = f (buffer str) (if true then return else return)"),
        ("tuple_buffer", "fn pair b ref buffer byte -> str, int = b, b.len\n"
                         "fn main = { var b = buffer byte; push b 42; let s, n = pair b; "
                         "assert s.len == n && s[0] == 42 }"),
        ("tuple_slice", "fn pair a view int -> view int, int = a, 2\n"
                        "fn relay a view int -> slice int, int = pair a\n"
                        "fn main = { var a = arr 2 int; a[1] = 42; let v, n = relay a; "
                        "assert v.len == n && v[1] == 42 }"),
        ("tuple_lend", "global a arr 2 byte\nfn pair -> view byte, int = { a, 2 }\n"
                       "fn main = { let v, n = pair (); v[0] = 42; assert n == 2 && a[0] == 42 }"),
        ("tuple_array", "global a arr 2 byte\nfn pair -> str, int = a, 2\n"
                        "fn main = { let s, n = pair (); assert s.len == n }"),
        ("tuple_loop", "{ let n = 1; var a, b = { n, n }; while a < 4 { a = a + 1; b = b + a }; assert b == 10 }"),
        ("tuple_forward", "fn pair x T -> T, bool = x, true\nfn relay x T -> T, bool = pair x\n"
                          "fn main = { let a, _ = relay 42; let b, ok = relay false; assert a == 42 && !b && ok }"),
        ("tuple_argument", "fn pair x int -> int, bool = x, true\nfn id x T -> T = x\n"
                           "fn main = { let a, ok = id (pair 42); assert a == 42 && ok }"),
        ("tuple_choice", "fn next v int -> int = v + 1\nfn main = { var i = 0; "
                         "let a, b = if true then { { i = next i; i }, next i } else { 0, 0 }; assert a == 1 && b == 2 }"),
        ("record", "type R = rec a byte, b int, c bool, d f32\n"
                   "fn main = { var r = R { 3, 4, true, 1.5 }; let prior = r; r.b = 9; "
                   "assert r.b == 9 && prior.b == 4 && prior.a == 3 && r.c && r.d == 1.5 }"),
        ("global_record", "type R = rec tag byte, n int, ready bool\nglobal lead byte = 7\n"
                          "global r R = R { n = 42, tag = 3 }\nglobal tail byte = 5\n"
                          "fn main = { let saved = r; r.ready = true; assert r.ready && !saved.ready; "
                          "r = R { }; assert r.n == 0 && saved.n == 42 && saved.tag == 3 && lead == 7 && tail == 5 }"),
        ("global_record_call", "type R = rec x u16, y byte\nglobal r R\nfn change -> int = { r.x = 0; 1 }\n"
                               "fn add a R, b int -> int = int a.x + b\n"
                               "fn main = { r.x = 41; assert add r (change ()) == 42; assert r.x == 0 && r.y == 0 }"),
        ("record_named", "type R = rec a byte, b int, c bool\n"
                         "fn main = { var n = 0; var r = R { b = { n = n + 1; n }, a = byte (n + 1) }; "
                         "assert r.a == 2 && r.b == 1 && !r.c; r = R { }; assert r.b == 0 }"),
        ("record_positions", "type A = rec x int, y byte\ntype B = rec y byte, x int\n"
                             "fn get v T -> int = v.x\n"
                             "fn main = { assert get (A { 42, 0 }) == 42; assert get (B { 0, 17 }) == 17 }"),
        ("record_call", "type R = rec len int, ok bool\n"
                        "fn make n int -> R = { if n == 0 then return R { }; R { n, true } }\n"
                        "fn get r R, extra int -> int = r.len + extra\n"
                        "fn main = { var r = make 42; assert get r (if true then { r.len = 1; 0 } else 1) == 42; "
                        "assert r.len == 1 && !(make 0).ok }"),
        ("record_choice", "type R = rec n int\nfn id v T -> T = v\n"
                          "fn main = { var a = R { 3 }; var b = if true then a else R { }; "
                          "a.n = 4; for i in 0..3 { b.n = b.n + i }; assert (id b).n == 6 && (id a).n == 4 }"),
        ("generic_id", "fn id x T -> T = x\nfn main = { assert id 42 == 42; assert id true }"),
        ("generic_nested", "fn id x T -> T = x\nfn relay x T -> T = id (id x)\n"
                           'fn main = { assert relay true; assert relay 42 == 42; assert (relay "ab")[1] == 98 }'),
        ("generic_loop", "fn last x T, y T -> T = { var v = x; for _ in 0..2 { v = y }; v }\n"
                         'fn main = { assert last 1 2 == 2; assert last (u16 1) (u16 2) == 2; assert last false true }'),
        ("generic_view", "fn first a view T -> T = a[0]\n"
                         "fn main = { var a = arr 2 int; a[0] = 41; var b = arr 3 byte; b[0] = 9; "
                         "assert first a == 41; assert first b == 9 }"),
        ("generic_array", "fn id x T -> T = x\nfn main = { var a = arr 2 int; a[1] = 7; let b = id a; "
                          "a[1] = 8; assert b[1] == 7; assert id 3 == 3 }"),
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
        ("skipped_index_writes", "{ var b = buffer int; push b 1; " + first + loops +
                                 "b[{ " + writes + "0 }] = if true then return else return }"),
        ("skipped_arg_writes", "fn f a int, b int = { let _ = a; let _ = b }\nfn main = { " + first + loops +
                               "f (if true then return else return) (if true then { " + writes + "0 } else 0) }"),
        ("never_stored", "{ " + first + loops + interrupted + "}"),
        ("panic_return", "{ panic (if false then return else return); assert false }"),
        ("print_return", 'fn early -> int = { write "first"; 1 }\nfn late -> int = { assert false; 2 }\n'
                         'fn main = { print (early ()) (if true then return else return) (late ()); assert false }'),
        ("quit", "{ exit 0; assert false }"),
        ("panic_probe", r'{ write "before\n"; panic "probe panic\n" }'),
        ("nopresult", "fn value -> int = { nop (); nop (); nop () }\nfn main = { assert value () == 0 }"),
        ("noplocal", "{ let a = { nop (); nop () }; assert a == 0 }"),
        ("nopdiscard", "{ nop (); nop () }"),
        ("nopnested", '{ { { print "nested"; nop () } } }'),
        ("nopsite", '{ nop (); write "pre"; assert false }'),
        ("mixedprint", r'{ print "int " (-17) " byte " (byte 7) " flag " true " float " (f32 1.25) "\n" }'),
        ("literal_comment", '{ print "ok" }'),
        ("custom_print", "{ print 42 }"),
        ("dead_print", "{ print true; return; let _ = printlen }"),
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
        ("shorter_global", 'global name str = "abc"\nfn main = { var n = 0; '
                           'for _ in name { name = "x"; n = n + 1 }; assert n == 1 }'),
        ("rebound_global", 'global name str = "abc"\nfn main = { var n = 0; '
                           'for c in name { name = "xyz"; n = n + int c }; assert n == 97 + 121 + 122 }'),
        ("asset_global", f'const A str = blob "{shader}"\nglobal shader str = A\n'
                         'global first byte = shader[0]\nglobal saved str = shader\n'
                         'fn main = { assert shader.len > 1; shader = "x"; assert shader.len == 1; '
                         'assert saved.len == A.len && saved[0] == first; shader = A; assert shader.len == A.len }'),
        ("asset_fault", f'const A str = blob "{shader}"\nconst B str = blob "{shader}"\n'
                        "global init int = { assert A.len != B.len; 1 }\nfn main = { let _ = init }"),
        ("global_fault", f"global {long_name} int = 1\n"
                         f'global init int = {{ assert {long_name} == 0; panic "later"; 1 }}\n'
                         f"fn main = {{ return; let _ = {long_name}; let _ = init }}"),
        ("sequence_stop", '{ var a = copy "AB"; print a (if true then return else return) }'),
        ("build_move", Path("lang/test/build_move.g").read_text()),
        ("buffer_record", "type R = rec tag byte, x int\n"
                          "fn main = { var a = buffer R; push a R { 1, 42 }; push a R { }; "
                          "a[1] = a[0]; a[0].x = 7; let r = a[1]; var b = a; trim a; "
                          "assert r.x == 42 && b[0].x == 7 && b[1].tag == 1 && b[1].x == 42 }"),
        ("generic_buffer", "type Box T = rec v T\n"
                           "fn wrap x T -> buffer (Box T) = { var a = buffer (Box T); push a Box { x }; a }\n"
                           "fn main = { var a = buffer (Box int); push a Box { 42 }; "
                           "let b = wrap (byte 7); assert a[0].v == 42 && b[0].v == 7 }"),
        ("record_iterator", "type R = rec x int\n"
                            "fn main = { var b = buffer R; push b R { 42 }; "
                            "for p in b { b[0].x = 9; assert p.x == 42 }; assert b[0].x == 9 }"),
        ("record_buffer_call", "type R = rec x int\n"
                               "fn set a ref buffer R = { a[0].x = 9 }\n"
                               "fn produce a buffer R -> buffer R = { var b = a; set b; b }\n"
                               "fn main = { var b = buffer R; push b R { 42 }; "
                               "assert (produce b)[0].x == 9 && b[0].x == 42 }"),
        ("build_buffer", Path("lang/test/build_buffer.g").read_text()),
        ("stack_calls", "fn make n int -> buffer int = { var a = buffer int; push a n; a }\n"
                        "fn relay x A -> A = x\n"
                        "fn build n int -> buffer int = { return relay (make n) }\n"
                        "fn main = { let a = build 42; let b = build 7; assert a[0] == 42 && b[0] == 7 }"),
        ("stack_siblings", "fn make n int -> buffer int = { var a = buffer int; push a n; a }\n"
                           "fn pair x buffer int, y buffer int -> int = x[0] * 10 + y[0]\n"
                           "fn main = { assert pair (make 4) (make 2) == 42 }"),
        ("global_bound_ref", "type Row = rec k byte, x int\nglobal rows buffer 2 Row\nglobal next int = 21\n"
                             "fn add xs ref buffer 2 Row = { push xs (Row { 1, next }); push xs (Row { 2, next }) }\n"
                             "fn main = { add rows; var total = 0; for r in rows { total = total + r.x }; "
                             "trim rows; assert total == 42 && rows.len == 0 && next == 21 }"),
        ("held_copy", 'type S = rec text str\nfn change x ref S = { x.text = "a" }\n'
                      'fn get -> S = S { "abcdefghijklmnopq" }\n'
                      'fn main = { var a = get (); let b = a; change a; assert a.text.len == 1; '
                      'assert b.text[16] == 113; a = S { b.text[1..3] }; assert a.text[0] == 98; write a.text }'),
        ("held_branch", 'type S = rec text str\nfn pick flag bool -> byte = { '
                        'let a = if flag then S { "a" } else S { "b" }; a.text[0] }\n'
                        'fn main = { assert pick true == 97; assert pick false == 98 }'),
        ("held_fields", 'type R = rec n int, s str, t str\n'
                        'fn main = { let a = R { 3, "abc", "def" }; assert a.s.len == a.n && a.t[0] == 100 }'),
        ("held_typed", "type T = rec v slice int\n"
                       "fn main = { var a = arr 3 int; a[0] = 42; let b = T { v = a[0..3] }; "
                       "a[0] = 0; assert b.v[0] == 42 }"),
        ("record_tail_bytes", "type Pool = rec n int, bytes buffer byte\n"
                              "fn set p ref Pool = { store p.bytes 0 (byte 42); assert load byte p.bytes 0 == 42 }\n"
                              "fn main = { var p = Pool { }; push p.bytes 7; set p; assert p.bytes[0] == 42 }"),
        ("record_tail_reset", "type Pool = rec n int, bytes buffer byte\n"
                              "fn reset q ref Pool = { q = Pool { n = q.bytes.len } }\n"
                              "fn main = { var p = Pool { }; push p.bytes 42; reset p; "
                              "assert p.n == 1 && p.bytes.len == 0 }"),
        ("record_tail_replace", "type Pool = rec n int, bytes buffer byte\n"
                                "fn replace q ref Pool, p Pool = { q = p }\n"
                                "fn main = { var p = Pool { }; push p.bytes 42; var q = Pool { }; "
                                "replace q p; q.bytes[0] = 1; assert p.bytes[0] == 42 && q.bytes[0] == 1 }"),
        ("record_tail_tuple", "type Pool = rec n int, bytes buffer byte\n"
                              'fn pair x int -> int, str = x, "x"\n'
                              "fn size a slice int -> int = a.len\n"
                              "fn main = { var p = Pool { }; push p.bytes 42; let x, b = pair p.bytes.len; "
                              "assert x == 1 && b.len == 1; var ns = arr 3 int; assert size ns[1..3] == 2 }"),
        ("record_tail_option", "type Pool = rec n int, bytes buffer byte\n"
                               "type Foo = enum A | B\n"
                               "fn main = { var p = Pool { }; push p.bytes 42; let a = Some A; "
                               "let b = try a; match b { A => assert p.bytes[0] == 42; B => assert false } }"),
        ("record_tail_assign", "type Pool = rec n int, bytes buffer byte\n"
                               "fn main = { var p = Pool { }; push p.bytes 42; var q = Pool { }; "
                               "q = p; q.bytes[0] = 0; assert p.bytes[0] == 42 && q.bytes[0] == 0 }"),
        ("opt_ref", Path("tests/compiler/opt_ref.g").read_text()),
        ("opt_ref_match", "fn set x opt ref int = { match x { Some p => p = 42; None => { } } }\n"
                          "fn main = { var n = 7; let x = if n == 7 then Some (ref n) else None; "
                          "set x; assert n == 42 }"),
        ("opt_view", "fn pass x opt view int -> opt view int = x\n"
                     "fn set x opt view int = { if let p = pass x then p[0] = p.len }\n"
                     "fn main = { var a = arr 3 int; set None; set a[1..3]; "
                     "assert a[0] == 0 && a[1] == 2 && (try pass a).len == 3 }"),
        ("opt_view_match", "fn set x opt view int = { match x { Some p => p[0] = p.len; None => { } } }\n"
                           "fn main = { var a = arr 2 int; set a; assert a[0] == 2 }"),
        ("tails", Path("tests/compiler/tails.g").read_text()),
        ("record_tail", "type Pool = rec n int, bytes buffer byte\n"
                        "fn add p ref Pool = { push p.bytes 42 }\n"
                        "fn main = { var p = Pool { n = 1 }; add p; var q = p; q.bytes[0] = 1; "
                        "var n = 0; for b in p.bytes { n = n + int b }; "
                        "assert n == 42 && p.n == 1 && q.bytes[0] == 1 }"),
        ("record_tail_ref", "type Pool = rec n int, bytes buffer byte\n"
                            "fn add xs ref buffer byte = { push xs 42 }\n"
                            "fn main = { var p = Pool { }; add p.bytes; assert p.bytes[0] == 42 }"),
        ("record_tail_rows", "type Row = rec k byte, n int\ntype Pool = rec n u16, rows buffer Row\n"
                             "fn main = { var p = Pool { n = 1 }; push p.rows (Row { 1, 42 }); "
                             "assert p.rows[0].n == 42 }"),
        ("global_arrays", "type Row = rec k byte, x int\nglobal rows arr 2 Row\nglobal active buffer 2 Row\n"
                          "fn main = { rows[0].x = 42; push active rows[0]; assert active[0].x == 42; "
                          "trim active; assert active.len == 0 }"),
        ("global_buffer_call", "fn make x int -> buffer int = { var b = buffer int; push b x; b }\n"
                               "global a buffer int = make 42\n"
                               "fn main = { assert a[0] == 42; a = make 7; assert a[0] == 7 }"),
        ("global_buffer_ref", "global a buffer int\nglobal b buffer int\n"
                              "fn set x ref buffer int = { x = a }\n"
                              "fn main = { push a 42; { let r = ref b; r = a }; "
                              "assert b.len == 1 && b[0] == 42; a[0] = 7; assert b[0] == 42; "
                              "set b; assert b[0] == 7 }"),
        ("global_buffer_zero", "global a buffer int\nglobal b buffer int = a\n"
                               "fn main = { assert b.len == 0 }"),
        ("global_buffer_early", "global a buffer int\nfn setup -> int = { push a 42; a.len }\n"
                                "global n int = setup ()\nfn main = { assert n == 1 && a[0] == 42 }"),
        ("global_buffer", "global a buffer int = buffer int\nglobal b buffer int\n"
                          "fn add x ref buffer int = { push x 42 }\n"
                          "fn main = { add a; b = a; let c = b; a = buffer int; "
                          "{ let r = ref b; r[0] = 7 }; assert a.len == 0 && b[0] == 7 && c[0] == 42; "
                          "let q = ref b; trim q; assert b.len == 0 }"),
        ("build_trim", Path("lang/test/build_trim.g").read_text()),
        ("build_trim_return", Path("lang/test/build_trim_return.g").read_text()),
        ("build_lend_some", Path("lang/test/build_lend_some.g").read_text()),
        ("build_replace_handle", Path("lang/test/build_replace_handle.g").read_text()),
        ("build_arr", Path("lang/test/build_arr.g").read_text()),
        ("array_forward", "fn check b view byte, n int = { assert b.len == n }\n"
                          "fn show x ref arr byte = { check x 2; print x x.len }\n"
                          'fn main = { var a = copy "AB"; show a }'),
        ("buffer_ref_copy", "fn clone x ref buffer int -> buffer int = copy x\n"
                            "fn test x ref buffer int = { var y = copy x; push y 2; assert x.len == 1 && y.len == 2 }\n"
                            "fn main = { var a = buffer int; push a 1; test a; let y = clone a; a[0] = 3; "
                            "assert y[0] == 1 }"),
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
        ("grow_closed", "{ var a = buffer int; push a 3; { let v = a[0..1]; assert v[0] == 3 }; "
                        "a = buffer int; push a 42; let w = a[0..1]; assert w[0] == 42 }"),
        ("bound_field", "type Row = rec n byte, a buffer 3 int\n"
                        "fn main = { var x = buffer 3 int; push x 9; var r = Row { 1, x }; "
                        "push r.a ({ push r.a 2; 3 }); let q = r; trim r.a; "
                        "assert q.a.len == 3 && q.a[0] == 9 && q.a[1] == 2 && q.a[2] == 3 && r.a.len == 0 }"),
        ("bound_field_loop", "type Row = rec a buffer 2 int\ntype Table = rec row Row\n"
                             "fn fill a ref buffer 2 int = { push a 1; push a 2 }\n"
                             "fn main = { var t = Table { }; fill t.row.a; var n = 0; "
                             "for x in t.row.a { n = n + x; t.row.a[1] = 41 }; assert n == 42 }"),
        ("push_field_capture", "type Holder = rec rows buffer 2 arr 2 int\n"
                               "fn main = { var h = Holder { }; var a = arr 2 int; a[0] = 42; "
                               "push ({ a[0] = 7; ref h }).rows a; assert h.rows[0][0] == 42 && a[0] == 7 }"),
        ("bound_field_ref", "type Row = rec a buffer 3 int\n"
                            "fn main = { var r = Row { }; let a = ref r.a; push a 42; assert r.a[0] == 42 }"),
        ("counted_closed", "{ var a = buffer 2 int; for i in 0..3 { trim a; push a i; "
                           "let v = a[0..1]; assert v[0] == i } }"),
        ("trim_return", page_source + "fn main = { push rows[0].a 42; trim (page 0).a; let p = page 0; assert p.a.len == 0 }"),
        ("trim_scalar", "fn first v view byte -> byte = v[0]\n"
                        "fn main = { var a = buffer 3 byte; push a 42; let n = first a[0..1]; "
                        "trim a; push a 7; assert n == 42 && a[0..1].len == 1 }"),
        ("trim_convert", "{ var a = buffer u32; push a 42; let n = int a[0]; trim a; "
                         "assert n == 42 && a[0..0].len == 0 }"),
        ("trim_record_read", "type Row = rec value u32\n"
                             "fn main = { var a = buffer Row; push a Row { 42 }; let row = a[0]; "
                             "a[0].value = 7; let n = int a[0].value; trim a; "
                             "assert row.value == 42 && n == 7 && a[0..0].len == 0 }"),
        ("trim_record_assign", "type Row = rec value u32\n"
                               "fn main = { var a = buffer Row; push a Row { 42 }; var row = Row { 0 }; "
                               "row = a[0]; a[0] = a[0]; a[0].value = a[0].value + 1; trim a; "
                               "assert row.value == 42 && a[0..0].len == 0 }"),
        ("trim_generic", "fn first a view T -> T = a[0]\n"
                         "fn main = { var a = buffer int; push a 42; let n = first a[0..1]; "
                         "trim a; assert n == 42 }"),
        ("trim_element", "fn read v ref int -> int = copy v\n"
                         "fn main = { var a = buffer int; push a 42; let n = read a[0]; "
                         "trim a; assert n == 42 && a[0..0].len == 0 }"),
        ("trim_pair", "fn pair v view int -> int, bool = v[0], v.len == 1\n"
                      "fn main = { var a = buffer int; push a 42; let n, ok = pair a[0..1]; "
                      "trim a; assert n == 42 && ok && a.len == 0 }"),
        ("trim_result", "fn fill q ref buffer int -> bool = { push q 42; true }\n"
                        "fn main = { var q = buffer int; assert fill q; let other = arr 2 int; "
                        "let view_of_other = other[0..2]; trim q; assert fill q && view_of_other.len == 2 }"),
        ("trim_match", "fn sum xs slice int -> int = xs[0]\n"
                       "fn main = { var a = buffer int; for i in 0..2 { trim a; "
                       "match i { 0 => push a 40; _ => push a 42 }; assert sum a[0..1] == 40 + i * 2 } }"),
        ("trim_after_call", "fn reset xs ref buffer int = { trim xs; push xs 9 }\n"
                            "fn main = { var xs = buffer int; var ys = buffer int; push ys 7; "
                            "let v = ys[0..1]; trim xs; reset xs; assert xs[0] == 9 && v[0] == 7 }"),
        ("trim_explicit", "fn take x ref buffer 2 byte = { assert x.len == 1 }\n"
                          "fn read x view byte = { assert x[0] == 2 }\n"
                          "fn main = { var a = buffer 2 byte; push a 1; take (ref a); trim a; "
                          "push a 2; read a[0..1]; read a[0..1][0..1]; trim a; assert a.len == 0 }"),
        ("trim_after_print", "{ var b = buffer 2 byte; push b 65; print b[0..1][0..1] b.len; "
                             "trim b; push b 66; assert b.len == 1 && b[0] == 66 }"),
        ("grow_param", "fn put a ref buffer int, n int = { trim a; push a n; a[0] = a[0] + 1 }\n"
                       "fn relay b ref buffer int = put b 41\n"
                       "fn main = { var a = buffer int; push a 1; relay (ref a); assert a.len == 1 && a[0] == 42 }"),
        ("trim_other_param", "fn clear a ref buffer int, b ref buffer int = { let v = b[0..1]; "
                             "trim a; assert v[0] == 42 }\n"
                             "fn main = { var x = buffer int; var y = buffer int; push x 1; push y 42; "
                             "clear x y; assert x.len == 0 && y.len == 1 }"),
        ("trim_then_push", "fn refill a ref buffer int, b ref buffer int = { let v = b[0..1]; "
                           "trim a; if v.len == 0 then push a 0; push a v[0] }\n"
                           "fn main = { var x = buffer int; var y = buffer int; push x 1; push y 42; "
                           "refill x y; assert x.len == 1 && x[0] == 42 }"),
        ("trim_other_view", "fn clear a ref buffer 2 byte, v view byte = { trim a; assert v[0] == 42 }\n"
                            "fn main = { var x = buffer 2 byte; var y = buffer 2 byte; push x 1; push y 42; "
                            "clear x y[0..1]; assert x.len == 0 }"),
        ("bound_param", "fn add a ref buffer 3 byte -> int = { push a 42; for v in a { assert v == 42 }; a.len }\n"
                        "fn main = { var a = buffer 3 byte; assert add a == 1; assert a[0] == 42 }"),
        ("grow_interrupted", "fn add a ref buffer int, n int = { push a n }\n"
                             "fn main = { var x = buffer int; add x (if true then return else return) }"),
        ("bound_interrupted", "fn add a ref buffer 2 int, n int = { push a n }\n"
                              "fn main = { var x = buffer 2 int; add (ref ref x) (loop { return }) }"),
        ("grow_disjoint", "{ var b = buffer int; var a = buffer int; push a 42; let xs = a[0..1]; "
                          "push b 1; trim b; assert xs[0] == 42 && b.len == 0 }"),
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
        ("grow_arms", "{ " + "".join(f"var p{i} = buffer int; push p{i} 2; " for i in range(63)) +
                      "assert (if true then { var a = buffer int; push a 42; a[0] } "
                      "else { var b = buffer int; push b 43; b[0] }) == 42 }"),
        ("grow_later", "fn f v int, k int = { var y = buffer int; push y v; push y k }\n"
                       "fn main = { f 1 2; f (if true then return else return) "
                       "(if true then { var x = buffer int; push x 2; x[0] } else 0) }"),
        ("grow_lhs", "fn f = { var y = buffer int; push y 1 }\n"
                     "fn main = { f (); var a = arr 3 int; a[{ var x = buffer int; push x 2; x[0] }] "
                     "= if true then return else return }"),
        ("grow_scalar", "{ assert { var a = buffer int; push a 42; { let r = a[0..1]; r[0] } } + "
                        "{ var x = buffer int; push x 2; x[0] } == 44 }"),
        ("grow_shared_interrupted", "fn f x int = { var a = buffer int; push a x }\n"
                             "fn mid = { var b = buffer int; push b 1; f (if true then return else return) }\n"
                             "fn main = { f 2; mid () }"),
        ("grow_skipped", "fn f x int = { var a = buffer int; push a x }\n"
                         "fn skip n int = { var b = buffer int; push b n; f n }\n"
                         "fn main = { skip (if true then return else return); f 1 }"),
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
        ("view_result", "fn tail a view i16 -> view i16 = a[1..3]\n"
                        "fn pick a slice i16 -> slice i16 = { return if a.len == 2 then a else a[1..2] }\n"
                        "fn main = { var a = arr 4 i16; let v = tail a[0..4]; v[1] = -7; "
                        "let r = pick v; assert r.len == 2 && r[1] == -7 && a[2] == -7 }"),
        ("block_view_result", "global a arr 3 u32\nfn get -> view u32 = { a }\n"
                             "fn main = { let v = get (); v[1] = 42; assert a[1] == 42 }"),
        ("array_slice_result", "global a arr 3 u32\nfn get -> slice u32 = a\n"
                               "fn main = { a[1] = 42; let v = get (); assert v.len == 3 && v[1] == 42 }"),
        ("scalar_view", "fn put x view i16 = { x[1] = -123 }\nfn read x slice i16 -> i16 = x[1..3][1]\n"
                        "fn main = { var a = arr 5 i16; put a[1..4]; assert read a == -123 }"),
        ("scalar_choice", "fn read x slice i32 -> i32 = x[0]\nfn main = { var a = arr 5 i32; a[1] = -7; "
                          "let t = if a[0] == 0 then a[1..4] else a[0..1]; assert read t == -7 }"),
        ("loops", Path("tests/compiler/loops.g").read_text()),
        # Keep the loop limit in a register so only the different bounds prevent unrolling.
        ("fill_bounds", "fn fill dst view byte, n int, ink byte = { for i in 0..n { dst[i] = ink } }\n"
                        "fn main = { var dst = arr 7 byte; fill dst 8 42 }"),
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
        ("build_global_empty", Path("lang/test/build_global_empty.g").read_text()),
        ("build_type_names", Path("lang/test/build_type_names.g").read_text()),
        ("build_fixed", Path("lang/test/build_fixed.g").read_text()),
        ("tuples", Path("tests/compiler/tuples.g").read_text()),
        ("global_record_option", "type Row = rec k byte, x int, y int\n"
                                 "global current opt Row = Some (Row { 1, 2, 3 })\nglobal next int = 9\n"
                                 "fn main = { assert (try current).y == 3; current = Row { 2, 3, 42 }; "
                                 "assert next == 9 && (try current).y == 42 }"),
        ("option_array", "{ var a = arr 2 int; a[1] = 42; let s = Some a; a[1] = 12; "
                         "assert (try s)[1] == 42; if let v = s then assert v[1] == 42 }"),
        ("option_bound", "{ var a = buffer 2 byte; push a 42; let s = Some a; trim a; "
                         "assert (try s).len == 1; assert (try s)[0] == 42 }"),
        ("option_record", "type Row = rec k byte, x int\n"
                          "fn set p ref opt Row = { p = Row { 1, 42 } }\n"
                          "fn main = { var a = Some (Row { }); set a; if let r = a then { a = None; "
                          "assert r.x == 42 } else assert false; if a then assert false }"),
        ("option_payload", "type Row = rec k byte, x int\n"
                           "fn unwrap v opt T -> T = { assert v; v }\n"
                           "fn main = { assert (unwrap (Some (Row { 1, 42 }))).x == unwrap (Some 42) }"),
        ("option_record_match", "type Row = rec k byte, x int\n"
                                "fn get r opt Row -> int = match r { Some v => v.x; None => 0 }\n"
                                "fn main = { assert get (Row { 1, 42 }) == 42 && get None == 0 }"),
        ("option_field", "type Pair = rec a byte, x opt i16, y opt int\n"
                         "fn main = { var p = Pair { 7, Some (i16 (-42)), None }; assert (try p.x) == -42; "
                         "p.y = 3; assert (try p.y) == 3; p.x = None; if p.x then assert false; assert p.a == 7 }"),
        ("option_narrow", "type Row = rec x opt int, y opt bool\ntype Box = rec row Row\n"
                          "fn main = { let p = Box { Row { 42, Some false } }; assert p.row.x; "
                          "assert p.row.x == 42; if p.row.y then assert !p.row.y else assert false }"),
        ("option_nested", "type Row = rec tag byte, x opt int\ntype Box = rec row Row, y opt i32\n"
                          "fn main = { var p = Box { Row { 1, 3 }, 4 }; p.row.x = 5; "
                          "assert (try p.row.x) == 5 && (try p.y) == 4 }"),
        ("option_named", "type Pair = rec x opt int, n int, y opt byte\n"
                         "global p Pair\nfn set -> int = { p.x = Some 7; 42 }\n"
                         "fn main = { p.x = 3; let q = Pair { y = 5, x = p.x, n = set () }; "
                         "assert (try q.x) == 3 && (try p.x) == 7 && (try q.y) == 5 && q.n == 42 }"),
        ("option_implicit", "type Pair = rec x opt int, y opt byte\n"
                            "fn make x int -> Pair = Pair { x, 7 }\n"
                            "fn main = { var p = Pair { }; if p.x then assert false; p = make 42; "
                            "if let x = p.x then assert x == 42 else assert false }"),
        ("option_value", "fn choose yes bool -> opt i16 = if yes then i16 (-12) else None\n"
                         "fn main = { if let n = choose true then assert n == -12 else assert false; "
                         "if let _ = choose false then assert false; try true }"),
        ("option_order", "global n int\nfn bump -> int = { n = n + 1; n }\n"
                         "fn pair a opt int, b opt int -> int = try a * 10 + try b\n"
                         "fn main = { assert pair (bump ()) (Some (bump ())) == 12 && n == 2 }"),
        ("option_capture", "global data arr 2 int\nfn change -> int = { data[1] = 7; 1 }\n"
                           "fn read x arr 2 int, i opt int -> int = x[try i]\n"
                           "fn main = { data[1] = 42; assert read data (change ()) == 42 && data[1] == 7 }"),
        ("option_view", "fn read x view int, i opt int -> int = x[try i]\n"
                        "fn main = { var data = arr 2 int; data[1] = 42; assert read data 1 == 42 }"),
        ("option_arrays", '{ let x = if let _ = Some 42 then arr 3 int else arr 3 int; assert x[0] == 0; '
                          'var a = arr 2 byte; let y = if let _ = Some 42 then "hi" else a; assert y.len == 2 }'),
        ("option_copy", "fn read x opt int, i opt int -> int = try x + try i\n"
                        "fn main = { var x = Some 41; assert read x (int { x = 0; 1 }) == 42 }"),
        ("global_option", "global first byte = 7\nglobal value opt int = 42\nglobal last opt byte\n"
                          "fn main = { assert first == 7 && try value == 42; if last then assert false; "
                          "last = 9; value = None; assert try last == 9; if value then assert false }"),
        ("global_option_call", "global x opt i16 = Some (i16 (-1))\nfn pick -> opt i16 = x\n"
                               "global y opt i16 = pick ()\nfn main = { x = 7; assert try y == -1 && try x == 7 }"),
        ("option_guard", "{ let x = Some (f32 2.5); assert x; assert x == 2.5; "
                         "var y = Some (byte 42); y = None; y = 7; assert try y == 7 }"),
        ("enum_tags", "type Key = enum#u64 Zero#0 | Small#7 | Big#0xffffffffffffffff\n"
                      "global key Key = Big\n"
                      "fn pick k Key -> Key = match k { Zero | Small => Big; Big => Small }\n"
                      "fn main = { assert (u64 key) == 0xffffffffffffffff; key = pick key; "
                      "assert key == Small && (pick Zero) != Zero }"),
        ("enum_init", "type Shape = enum#u32 Circle#100 | Rect#512\n"
                      "global early Shape = current ()\nglobal later Shape = Rect\n"
                      "fn current -> Shape = later\nfn main = { let _ = early }"),
        ("enum_order", "type Kind = enum NoneHere | First | Second\n"
                       "fn main = { var k = First; k = Second; "
                       "assert (match k { NoneHere => 0; First => 1; Second => 2 }) == 2 }"),
        ("enum_payload", "type Event = enum#u16 Skip#0 | Move#256 x int | Key#511 b byte, n i16, flag bool\n"
                         "global event Event = Key { flag = true, n = -7, b = 2 }\n"
                         "fn get e Event -> int = match e { Move x => x; Skip => 0; "
                         "Key b n f => if f then int b - int n else 1 }\n"
                         "fn main = { assert get event == 9; event = Move { 42 }; "
                         "assert get event == 42 && get Skip == 0 && (u16 event) == 256 }"),
        ("enum_return", "type E = enum A v int | B w int\n"
                        "fn main = { let _ = B { { return; 1 } }; assert false }"),
        ("enum_generic", "type Holder T = enum Full v T | Empty\n"
                         "fn main = { let x = Full { 42 }; assert (match x { Full v => v; Empty => 0 }) == 42 }"),
        ("scalar_reference", "fn add n ref int = { n = (copy n) + 1 }\n"
                             "fn relay n ref int = add n\n"
                             "fn main = { var x = 2; let p = ref x; x = 5; "
                             "for _ in 0..3 { relay p; x = x + 1 }; assert x == 11 && copy p == 11 }"),
        ("scalar_specialization", "fn set x ref int = { x = 42 }\n"
                                  "fn assign n T = { var m = n; set m }\n"
                                  "fn main = { var x = 1; assign (ref x); assign 1; assert x == 42 }"),
        ("assign_specialization", "fn assign n T = { var m = n; m = 42; let _ = m }\n"
                                  "fn main = { var x = 1; assign 1; assign (ref x); assert x == 42 }"),
        ("loop_specialization", "fn assign n T = { var m = n; m = n; for _ in 0..4 { m = 42 }; "
                                "var p = m; assert (copy (ref p)) == 42 }\n"
                                "fn main = { assign 2; var x = 1; assign (ref x); assert x == 42 }"),
        ("scalar_places", "type Box = rec n i16\nglobal g i16\n"
                          "fn set n ref i16 = { n = -42 }\n"
                          "fn main = { var b = Box { 1 }; var a = arr 3 i16; set b.n; set g; set a[1]; "
                          "assert b.n == -42 && g == -42 && a[1] == -42 && a[0] == 0 }"),
        ("array_ref_bytes", "{ var a = arr 8 byte; let p = ref a; store p 0 42; assert (load int p 0) == 42; "
                            "erasebytes p; assert a[0] == 0; let _ = randombytes p }"),
        ("array_ref_print", "{ var a = arr 2 byte; let p = ref a; a[0] = 65; a[1] = 66; print p; write p }"),
        ("array_ref_panic", "{ var a = arr 1 byte; a[0] = 65; let p = ref a; panic p }"),
        ("array_ref_join", "fn check x view int = { assert x.len == 2 }\n"
                           "fn main = { var a = arr 2 int; let p = ref a; let v = a[0..1]; "
                           "check (if false then v else p); check (match 1 { 0 => v; _ => p }); check (if true then p else v) }"),
        ("array_ref_return", "fn id x ref arr 2 byte -> ref arr 2 byte = x\n"
                             "fn viewit x ref arr 2 byte -> view byte = { return x }\n"
                             "fn text x ref arr 2 byte -> str = x\n"
                             "fn main = { var a = arr 2 byte; let p = id a; p[1] = 42; "
                             "assert (viewit p).len == 2 && (text p)[1] == 42 }"),
        ("array_reference", "type Row = rec tag byte, a arr 2 int\n"
                            "fn set a ref arr 2 int, n int = { assert a.len == 2; a[1] = n }\n"
                            "fn main = { var r = Row { }; set r.a 42; let p = ref r.a; let v = copy p; "
                            "set p 7; assert p[1] == 7 && v[1] == 42 && r.a[1] == 7 }"),
        ("array_ref_view", "fn useit a view int, n int = { a[1] = n }\n"
                           "fn f p ref arr 2 int = { useit p 42; var n = 0; for x in p { n = n + x }; assert n == 42 }\n"
                           "fn main = { var a = arr 2 int; f a; assert a[1] == 42 }"),
        ("array_ref_global", "global a arr 2 byte\n"
                             "fn set a ref arr 2 byte = { a[0] = 42 }\n"
                             "fn main = { var b = arr 2 byte; set (ref a); set b; "
                             "let x = ref b; assert a[0] == 42 && x[0..2][0] == 42 && x.len == 2 }"),
        ("array_field", "type Row = rec tag byte, cells arr 3 i16, n u32\n"
                        "fn set x ref i16 = { x = -42 }\n"
                        "fn main = { var a = Row { n = 8 }; set a.cells[1]; var b = Row { }; b.cells = a.cells; "
                        "a.cells[1] = 2; assert a.n == 8 && b.cells.len == 3 && b.cells[1] == -42 && b.cells[2] == 0 }"),
        ("array_field_capture", "type Row = rec cells arr 3 int, n int\n"
                                "fn main = { var a = arr 3 int; a[1] = 42; "
                                "let r = Row { cells = a, n = { a[1] = 4; 6 } }; "
                                "assert r.cells[1] == 42 && a[1] == 4 && r.n == 6 }"),
        ("array_field_call", "type Row = rec tag byte, cells arr 2 int\nglobal g Row\n"
                             "fn make a arr 2 int -> Row = Row { 1, a }\n"
                             "fn first a view int -> int = a[0]\n"
                             "fn main = { g.cells[0] = 42; let r = make g.cells; g.cells[0] = 0; "
                             "assert first r.cells == 42 && r.tag == 1 && g.cells[0] == 0 }"),
        ("nested_record", "type Inner = rec x i8, y u32, z i16\n"
                          "type Outer = rec b byte, i Inner, n i32, on bool\n"
                          "fn change p ref Inner = { p.x = -3 }\n"
                          "fn main = { var a = Outer { 1, Inner { -1, 2, 3 }, 4, true }; "
                          "var b = Outer { }; b.i = a.i; change a.i; b.i.z = -5; "
                          "assert b.i.x == -1 && a.i.x == -3 && b.i.z == -5 && a.i.z == 3 }"),
        ("nested_snapshot", "type Inner = rec x int\ntype Outer = rec i Inner, n int\n"
                            "fn main = { var a = Inner { 1 }; let b = Outer { i = a, n = { a.x = 4; 6 } }; "
                            "assert b.i.x == 1 && a.x == 4 }"),
        ("record_reference", "type Box = rec n int\n"
                             "fn change a ref Box -> int = { a.n = 10; 3 }\n"
                             "fn read a Box, x int -> int = a.n + x\n"
                             "fn get a ref Box -> int = read (copy a) (change a)\n"
                             "fn main = { var a = Box { 7 }; assert read a (change a) == 10; "
                             "let b = ref a; b.n = 4; assert get b == 7 && a.n == 10 }"),
        ("reference_choice", "type Box = rec n int\n"
                             "fn set x ref Box = { x.n = 10 }\n"
                             "fn main = { var a = Box { 1 }; var b = Box { 2 }; "
                             "set (if a.n == 1 then ref b else ref a); "
                             "set (match b.n { 10 => ref a; _ => ref b }); assert a.n == 10 }"),
        ("enum_reference", "type Event = enum Move x int | Skip\n"
                           "fn take e ref Event -> int = match e { Move n => { e = Skip; n }; Skip => 0 }\n"
                           "fn main = { var e = Move { 42 }; assert take e == 42 && take e == 0 }"),
        ("match_option", "global count int\nfn next -> opt int = { count = count + 1; count }\n"
                         "fn main = { let x = match next () { Some v => v; None => 0 }; "
                         "assert x == 1 && count == 1 }"),
        ("match_payload", "fn pick x opt i16 -> int = match x { None => 0; Some n => int n }\n"
                          "fn main = { assert pick None == 0 && pick (Some (i16 (-7))) == -7 }"),
        ("match_scopes", "fn add a opt int, b opt int -> int = match a { Some x => "
                         "match b { Some y => x + y; _ => x }; _ => 0 }\n"
                         "fn main = { assert add 20 22 == 42 && add 7 None == 7 && add None 1 == 0 }"),
        ("option_match", "fn pick n int -> opt int = match n { 0 => None; _ => 42 }\n"
                         "fn main = { assert try pick 2 == 42 }"),
        ("option_fail", "{ var x = Some 1; x = None; let _ = try x }"),
        ("try_fail", "{ try false }"),
        ("bytes_bad_load", "{ var b = arr 8 byte; let _ = load u64 b 1 }"),
        ("bytes_bad_store", "{ var b = arr 3 byte; store b 0 (i32 7) }"),
        ("bytes_bad_blit", '{ var b = arr 8 byte; std.blit b "short" }'),
        ("memory_create", "{ let _ = try memcreate 4097 }"),
        ("memory_map", "{ let m = try memcreate 4096; let _ = try map arr 3 byte m }"),
        ("maybe_pack", Path("src/tests/compiler/maybe_pack.g").read_text()),
        ("memory_releases", Path("tests/compiler/releases.g").read_text()),
        ("memory_mapped", Path("lang/test/build_map.g").read_text()),
        ("memory_atomic", Path("lang/test/build_atomics.g").read_text()),
        ("memory_clone", "{ if let _ = memcreate 4097 then assert false; "
                         "if let m = memcreate 4096 then { let n = clone m; drop m; "
                         "if let v = map n then assert v.len == 4096 else assert false } else assert false }"),
        ("memory_escape", "{ for i in 0..5 { let m = try memcreate 4096; if i == 0 then continue; "
                          "if i == 1 then break; drop m } }"),
        ("memory_result", "fn get early bool -> arr 4 byte = { let m = try memcreate 4096; "
                          "let a = try map arr 4 byte m; a[0][0] = 42; if early then return a[0]; a[0] }\n"
                          "fn main = { let a = get true; let b = get false; assert a[0] == 42 && b[0] == 42 }"),
        ("bytes_misaligned", "{ var b = arr 8 byte; let _ = std.atomic.load i32 b 1 }"),
        ("bytes_bad_atomic", "{ var b = arr 4 byte; let _ = std.atomic.load i32 b 1 }"),
        ("bytes_scalar", "{ var b = arr 24 byte; store b 1 (i16 (-123)); store b 3 (f32 2.5); "
                         "assert load i16 b 1 == -123 && load f32 b 3 == 2.5; assert walltime () > 0 }"),
        ("bytes_tuple", "fn pair -> byte, int = 1, 2\n"
                        "fn main = { var b = arr 16 byte; store b 0 (pair ()); "
                        "assert load byte b 0 == 1 && load int b 8 == 2 }"),
        ("bytes_record", "type Header = rec mark byte, n i16, x f32\n"
                         "fn main = { var b = arr 16 byte; let h = Header { 170, -1234, 3.5 }; store b 1 h; "
                         "assert load byte b 1 == 170 && load i16 b 3 == -1234 && load f32 b 5 == 3.5 }"),
        ("bytes_order", "global n int\nfn tick -> int = { n = n + 1; n }\n"
                        "fn main = { var b = arr 32 byte; store b[tick ()..32] (tick ()) (tick ()); "
                        "assert load int b 4 == 2 && n == 3 }"),
        ("byte_results", 'fn make -> arr byte = copy "abc"\n'
                         'fn get a ref buffer 5 byte -> byte = (sha256 a)[0]\n'
                         'fn main = { var a = buffer 5 byte; push a 97; push a 98; push a 99; '
                         'var data = make (); assert get a == 186 && (sha256 (ref a))[0] == 186; '
                         'assert (sha256 (ref data))[0] == 186 && (sha256 (make ()))[0] == 186; '
                         'assert (sha256 (copy "abc"))[0] == 186 && (sha256 (buffer byte))[0] == 227 }'),
        ("bytes_blit", "{ var b = arr 8 byte; std.blit b[0..4] \"abcd\"; std.blit b[1..5] b[0..4]; "
                       "assert b[1] == 97 && b[4] == 100 }"),
        ("bytes_grow", "fn more b ref buffer byte -> int = { push b 3; push b 4; 2 }\n"
                       "fn main = { var b = buffer byte; push b 1; push b 2; "
                       "std.atomic.store b[0..4] 0 (u16 (more b)); let first = load byte b[0..4] 0; "
                       "trim b; push b 1; push b 2; let old = std.atomic.add b[0..4] (more b) (u16 1); "
                       "assert first == 2 && old == 1027 && b.len == 4 && b[2] == 4 }"),
        ("bytes_atomic", "{ var b = arr 16 byte; std.atomic.store b 0 (i32 7); "
                         "assert std.atomic.add b 0 (i32 2) == 7; assert std.atomic.swap b 0 (i32 42) == 9; "
                         "assert std.atomic.cas b 0 (i32 42) (i32 8); std.atomic.fence (); assert std.atomic.load i32 b 0 == 8 }"),
        ("match_digit", "fn digit d u64 -> byte = match d { 0 => 48; 1 | 2 => 49; _ => 57 }\n"
                        "fn main = { assert digit 0 == 48 && digit 2 == 49 && digit 8 == 57 }"),
        ("match_nested", "const N int = -1\nfn pick x int -> int = match x { N => 7; 2 => "
                         "match x { 2 => 8; _ => 9 }; _ => 10 }\n"
                         "fn main = { assert pick (-1) == 7 && pick 2 == 8 && pick 0 == 10 }"),
        ("match_return", "fn run x int -> int = match x { 0 => return 7; _ => x }\n"
                         "fn main = { assert run 0 == 7 && run 1 == 1 }"),
        ("match_total", "fn pick x int -> int = match x { "
                        + "".join(f"{i} => return {i}; " for i in range(16))
                        + "_ => return -1 }\nfn main = { assert pick 7 == 7 && pick 20 == -1 }"),
        ("match_view", '{ var a = arr 3 byte; let v = match a[0] { 1 => "hi"; _ => a }; assert v.len == 3 }'),
        ("match_fixed", "{ var a = arr 3 int; a[0] = 2; let b = match a[0] { 2 => a; _ => arr 3 int }; "
                        "a[0] = 0; assert b[0] == 2 }"),
        ("match_groups", "fn pick x int -> int = { var y = 0; match x { "
                         + "".join(f"{i} => y = {i + 1}; " for i in range(18))
                         + "_ => y = 20 }; y }\nfn main = { for i in 0..18 { assert pick i == i + 1 }; assert pick 19 == 20 }"),
        ("zero", "{ let x = 0; let _ = 1 / x }"),
        ("nested_entry", "type Row = rec x byte, n int\ntype R = rec grid arr 2 arr 2 byte, rows arr 2 Row, y int\n"
                         "fn set x ref arr 2 byte, n byte = { x[0] = n }\n"
                         "fn main a R = { var b = a; set b.grid[0] 42; set (ref b.grid[1]) 8; "
                         "assert b.grid[0][0] == 42 && b.grid[1][0] == 8 && "
                         "a.y == 42 && a.grid[1][0] == 7 && a.rows[0].n == 3 }"),
        ("record_entry", "type Input = rec tag byte, n int, data arr 2 byte\nglobal answer int = 42\n"
                         "fn main arg Input = { var q = buffer int; push q arg.n; "
                         "assert arg.tag == 3 && q[0] == answer && arg.data[1] == 7 }"),
        ("named_bytes", "type Bytes = arr byte\nfn main data Bytes = { assert data.len == 8 }"),
        ("encode_record", "type Row = rec k byte, x int\n"
                          "fn main = { let a = encode (Row { 1, 42 }); let r = try decode Row a; "
                          "assert r.k == 1 && r.x == 42; if decode Row a[0..5] then assert false }"),
        ("encode_array", "{ var a = arr 2 int; a[1] = 42; let b = encode a; "
                         "assert (try decode arr 2 int b)[1] == 42 }"),
        ("encode_bound", "{ var a = buffer 2 int; push a 42; let b = encode a; "
                         "assert (try decode buffer 2 int b)[0] == 42 }"),
        ("encode_nested", "{ let a = Some (Some (int 42)); let b = encode a; "
                          "assert try (try (try decode opt opt int b)) == 42 }"),
        ("encode_block_iter", "fn get -> arr byte = encode (byte 2)\n"
                              "fn main = { var total = 0; for x in { { encode (byte 40) } } { total = total + int x }; "
                              "for x in get () { total = total + int x }; assert total == 42 }"),
        ("encode_scalar", "fn get -> arr byte = encode true\n"
                          "fn main = { let a = encode (int 42); let b = get (); assert (try decode int a) == 42; "
                          "assert try decode bool b; assert (encode (byte 42)).len == 1 }"),
        ("encode_argument", "fn size a slice byte -> int = a.len\n"
                            "fn main = { assert size (encode (u16 42)) == 2; "
                            "assert (try decode byte (encode (byte 42))) == 42 }"),
        ("decode_named", 'type Pixel = byte\nfn main = { let _ = try decode Pixel "*"; '
                         'if decode bool "x" then assert false; assert decode byte "*" }'),
        ("decode_scalar", '{ assert try decode byte "*" == 42; assert try decode bool "\\0" == false }'),
        ("fault", "{ assert true; assert false }"),
    ]:
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp)
            if name in ("scrub", "scrub_task", "child_args", "child", "task_frames", "nested_drop", "stack_sizes", "select_words", "build_blocks", "build_names", "build_select", "build_until", "build_co", "build_chan", "build_co_tags", "maybe_pack", "memory_releases", "memory_mapped", "memory_atomic", "opt_ref", "tails", "tuples", "build_global_empty", "build_type_names", "build_fixed", "dead_print", "array_ref_print", "array_forward", "trim_after_print", "build_move", "build_trim", "build_trim_return", "build_lend_some", "build_replace_handle", "build_buffer", "build_arr", "sequence_stop", "sequence_print", "array_print", "batch", "nopsite", "print_return", "mixedprint", "ordered", "fullprint"):
                (tree / "prelude.g").write_text(prelude)
            if name == "literal_comment":
                (tree / "prelude.g").write_text(prelude.replace("fn printflush =", "-- edited\nfn printflush ="))
            if name in ("custom_print", "custom_call", "custom_literal"):
                (tree / "prelude.g").write_text("fn printint n int = { assert n == 42 }\nfn printflush = { }\n")
            if name == "identity_copy":
                (tree / "std").mkdir()
                (tree / "std/instance.g").write_bytes(Path("src/std/instance.g").read_bytes())
            if name in ("bytes_blit", "bytes_bad_blit", "identity_copy"):
                (tree / "std.g").write_text(Path("src/std.g").read_text())
            if name.startswith("split_") or name == "mail_bytes":
                (tree / "std").mkdir()
                (tree / "std/mailbox.g").write_bytes(Path("src/std/mailbox.g").read_bytes())
            if name in ("memory_atomic", "bytes_grow", "bytes_atomic", "bytes_misaligned", "bytes_bad_atomic"):
                (tree / "std").mkdir()
                (tree / "std/atomic.g").write_text(Path("src/std/atomic.g").read_text())
            text = body if body.startswith(("-- ", "type ", "fn ", "scrub fn ", "const ", "global ")) else f"fn main = {body}"
            (tree / "probe.g").write_text(text + "\n")
            root, pack, _, _ = snapshot.freeze(tree, "probe.main")
            checked = tree / "control.in"
            subprocess.run([test.BUILD / "export", "--program", tree, "probe.main", checked], check=True)
            if name == "record_entry":
                (tree / "caller.g").write_text(
                    "fn main = { var b = arr 2 byte; b[1] = 7; "
                    "let child = try spawn prog probe.main probe.Input { 3, 42, b }; assert try await child == 0 }\n")
                caller_path = tree / "caller.in"
                subprocess.run([test.BUILD / "export", "--program", tree, "caller.main", caller_path], check=True)
                key, closure, _, _ = snapshot.freeze(tree, "caller.main")
                cases["caller"] = struct.pack("<I", 0xfffffff8) + key + lex.unit(closure), caller_path.read_bytes()
            request = struct.pack("<I", 0xfffffff8) + root + lex.unit(pack)
            assert name not in cases, name
            cases[name] = request, checked.read_bytes()

    def frozen(name, tree, program):
        root, pack, _, _ = snapshot.freeze(tree, program)
        checked = model_dir / "control.in"
        subprocess.run([test.BUILD / "export", "--program", tree, program, checked], check=True)
        cases[name] = struct.pack("<I", 0xfffffff8) + root + lex.unit(pack), checked.read_bytes()

    for name in ("hello", "entropy", "ask", "answer", "co_cache", "co_grow", "channel_cancel", "channel_private", "channel_promotion", "ride_cases", "lend", "queued_wait", "mail_batch", "math", "memory", "closed", "entry_bytes", "entry_empty", "grow", "panic", "record_append",
                 "compiler.assets", "compiler.bytes", "compiler.counted", "compiler.grants", "compiler.grant_reader", "compiler.inventory", "compiler.messages", "compiler.multi", "compiler.packets",
                 "compiler.printers", "compiler.ssa"):
        frozen(name, Path("src"), f"tests.{name}.main")
    stored = ("counter", "settings", "grow_lost", "user_old", "user_bad", "user")
    for name in stored:
        frozen(name, Path("src"), f"tests.{name}.main")
    stored += ("records",)
    frozen(catalog.FIRST, Path("src"), "tests.compiler.device.main")
    frozen(catalog.LOANS, Path("src"), "tests.display_lend.main")
    frozen("job", Path("src"), "tests.compiler.job.worker")
    frozen("job_caller", Path("src"), "tests.compiler.job.main")
    frozen("funded_parent", Path("src"), "tests.funded_parent.main")
    frozen("guest", Path("src"), "tests.compiler.guest.main")
    frozen("worker", Path("src"), "tests.entry.worker")

    # A frozen definition that prints refers to every printer. A spawned
    # cell still has just what the printers that it calls store.
    printing = Path("lang/test/tree_bound_print")
    for name in ("bound", "generic", "program"):
        frozen("printing." + name, printing, "app." + name)

    # Compare both the real pin and a complete, offline byte vocabulary.
    fixture = models.prepare(model_dir, model_dir)
    for program in models.MAINS:
        frozen("src." + program, Path("src"), program)
        frozen("model." + program, fixture, program)

    # An array in each frame makes a long chain exceed the cell stack.
    # Splitting it at an unconditional return drops a relocation
    # but the checked stack budget still includes the call in the tail.
    chain = ["type Row = rec v arr 40 int", "fn keep a ref Row, n int -> int = {\n  a.v[0] = n\n  n\n}", "fn f0 -> int = 1"]
    for i in range(1, 3300):
        call = f"f{i - 1} ()"
        body = f"{{ var a = Row {{ }}; keep a ({call}) }}" if i != 1650 else f"{{ return 1; {call} }}"
        chain.append(f"fn f{i} -> int = {body}")
    # A direct call to a function named arr still counts after return.
    chain.extend(["global g arr 3 int", "fn arr -> arr 3 int = { let _ = f3299 (); g }",
                  "fn main = { return; let _ = arr () }"])

    # The C snapshot or checked stream cannot represent these cases.
    # Check the same stored definitions directly, including dead uses.
    # Both block results hold their element places until the assertion ends.
    live = "".join(f"  var p{i} = buffer int\n  push p{i} 3\n" for i in range(63)).encode()
    refusals = []
    for name, why in (("missing", "app.missing:1 Persistent chess needs"), ("writer", "app.writer:1 Persistent chess writes"),
                      ("unbound", "app.unbound:1 Persistent app needs"), ("marks", "app.marks:1 Persistent chess writes"),
                      ("starts", "app.starts:1 Persistent chess needs"), ("nested", "app.starts:1 Persistent chess needs")):
        root, pack, _ = snapshot.source(printing, "app." + name)
        refusals.append((struct.pack("<I", 0xfffffff8) + root + lex.unit(pack), f"E030 {why} shared"))
    # A scalar result releases argument borrows only after the
    # call. Returning a view keeps its source live in the caller.
    buffer = b"  var b = buffer int\n  push b 1\n"
    one = struct.pack("<I", 1)
    for leaf, body, why in [
        (b"fn f a view int, n int -> bool = a[0] == n",
         buffer + b"  assert @f b[0..1] (if true then {\n    trim b\n    1\n  } else 0)", "E022 main:3 "),
        (b"fn f a view int -> view int = a",
         buffer + b"  let v = @f b[0..1]\n  trim b\n  assert v[0] == 1", "E022 main:4 "),
    ]:
        leaf = b"\x01" + leaf + b"\n"
        main = b"\x01fn main = {\n" + body + b"\n}\n"
        callee = b"\x04" + one + b"f\0" + snapshot.digest(leaf) + bytes(4)
        caller = b"\x04" + one + b"main\0" + snapshot.digest(main) + one + b"f\0" + snapshot.digest(callee)
        pack = lex.unit(caller, main, callee, leaf)
        raw = struct.pack("<I", 0xfffffff8) + snapshot.digest(caller) + lex.unit(pack)
        refusals.append((raw, why))
    # The checked snapshot refuses the shrink, so assemble the
    # definitions directly. Both paths invalidate the same view.
    data = b"\x01global b buffer int\n"
    glob = b"\x04" + one + b"b\0" + snapshot.digest(data) + bytes(4)
    for reset, call, site in [
        (b"fn reset = { trim @b }", b"@reset ()", "main:3"),
        (b"fn reset f (fn ref buffer int) = f @b", b"@reset { trim it }", "main:3"),
        (b"fn reset x ref buffer int, f (fn ref buffer int) = f x", b"@reset @b { trim it }", "main:3"),
        (b"fn reset f (fn ref buffer int, view int) = f @b @b[0..1]",
         b"@reset { x a => assert x.len == a.len }", "reset:1"),
        (b"fn reset -> ref buffer int = ref @b", b"trim (@reset ())", "main:3"),
        (b"fn reset x ref buffer int = { trim x }", b"@reset @b", "main:3"),
    ]:
        leaf = b"\x01" + reset + b"\n"
        edge = b"b\0" + snapshot.digest(glob)
        callee = b"\x04" + one + b"reset\0" + snapshot.digest(leaf) + (one + edge if b"@b" in reset else bytes(4))
        main = b"\x01fn main = {\n  push @b 42\n  let v = @b[0..1]\n  " + call + b"\n  assert v[0] == 42\n}\n"
        caller = b"\x04" + one + b"main\0" + snapshot.digest(main) + struct.pack("<I", 2) + edge + b"reset\0" + snapshot.digest(callee)
        pack = lex.unit(caller, main, glob, data, callee, leaf)
        refusals.append((struct.pack("<I", 0xfffffff8) + snapshot.digest(caller) + lex.unit(pack), f"E022 {site} "))
    row = b"\x01type Row = rec v view byte\n"
    declaration = b"\x04" + one + b"Row\0" + snapshot.digest(row) + bytes(4)
    for body, error in [
        (b"  let r = @Row { a }\n  trim a\n  assert r.v[0] == 2", "E022 main:4 "),
        (b"  let r = @Row { a }\n  let q = r\n  trim a\n  assert q.v[0] == 2", "E022 main:5 "),
        (b"  var d = arr 1 byte\n  var r = @Row { d }\n  r.v = a\n  trim a\n  assert r.v[0] == 2", "E022 main:6 "),
        (b"  let r = @Row { }\n  assert r.v.len == 0", "E009 main:3 "),
    ]:
        main = b"\x01fn main = {\n  var a = buffer byte\n  push a 2\n" + body + b"\n}\n"
        caller = b"\x04" + one + b"main\0" + snapshot.digest(main) + one + b"Row\0" + snapshot.digest(declaration)
        raw = struct.pack("<I", 0xfffffff8) + snapshot.digest(caller) + lex.unit(lex.unit(caller, main, declaration, row))
        refusals.append((raw, error))
    for value, main, why in [
        (None, live + b"  var x = buffer int\n  push x 1\n  var y = buffer int\n  push y 2\n", "E026 main:129 "),
        (None, live + b"  assert {\n    var a = buffer int\n    push a 42\n    a[0]\n  } + "
                      b"{\n    var b = buffer int\n    push b 0\n    b[0]\n  } == 42\n", "E026 main:127 "),
        (b"x" * 16384, b"  @X\n" * 128 + b"  assert @X[0] == 120\n", None),
        (b"x" * 16384, b"  @X\n" * 256, "literal pool capacity"),
        (b"\\q", b"  return\n  let _ = @X\n", "E010 main:2 "),
        (None, b"  var b = buffer int\n  push b 1\n  let v = b[0..1]\n  b = buffer int\n  assert v[0] == 1\n",
         "E022 main:4 "),
        (None, b"  var b = buffer byte\n  push b 42\n  let v = b[0..1]\n  let _ = load byte b[0..1] 0\n"
               b"  trim b\n  assert v[0] == 42\n", "E022 main:5 "),
        (None, b"  var a = buffer 2 int\n  return\n  let r = push a 66\n  trim a\n  r = 0\n",
         "E022 main:4 "),
        (None, b"  var a = buffer 2 byte\n  push a 65\n  print (push a 66) {\n    trim a\n    loop { return }\n  }\n",
         "E022 main:3 "),
        (None, b"  var a = buffer 1 int\n  push a 7\n  let v = a[0..1]\n  trim a\n  assert v[0] == 7\n",
         "E022 main:4 "),
        (None, b"  var a = buffer int\n  push a 7\n  for x in ({\n    let v = a[0..1]\n    v\n  }) {\n"
               b"    trim a\n    assert x == 7\n  }\n", "E022 main:3 "),
        (None, b"  var a = buffer 1 int\n  push a 7\n  for x in a[0..1] {\n    trim a\n    assert x == 7\n  }\n",
         "E022 main:3 "),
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
    # Clearing the record needs three slots above the live field values.
    fields = ", ".join(f"a{i} byte" for i in range(254))
    values = ", ".join("1" for _ in range(254))
    # With one earlier argument live even 253 fields leave too little room.
    nested = (f"type R = rec {fields.rsplit(', ', 1)[0]}\nfn sink x int, y R = {{ }}\n"
              f"fn main = sink 42 (R {{ {values.rsplit(', ', 1)[0]} }})")
    rejected = []
    split = b"\x01fn split port cap Mailbox -> wchan T, rchan T\n"
    leaf = b"\x04" + one + b"std.mailbox.split\0" + snapshot.digest(split) + bytes(4)
    for payload, extra, error, site in [
        (b"int", b"drop p", 27, 2),
        (b"int", b"drop tx", 27, 3),
        (b"int", b"if true then drop rx", 27, 4),
        (b"int", b"for _ in 0..2 { drop tx }", 27, 2),
        (b"int", b"for _ in 0..1 { tx = tx }", 27, 2),
        (b"int", b"return\n  let _ = tx", 27, 4),
        (b"buffer int", b"", 29, 1),
        (b"cap Any", b"", 25, 1),
        (b"cap Channel", b"", 25, 1),
    ]:
        text = (b"\x01fn main p cap Mailbox = {\n  var tx, rx = @std.mailbox.split " + payload + b" p\n" +
                (b"  " + extra + b"\n" if extra else b"") + b"  drop tx\n  drop rx\n}\n")
        group = b"\x04" + one + b"main\0" + snapshot.digest(text) + one + b"std.mailbox.split\0" + snapshot.digest(leaf)
        raw = struct.pack("<I", 0xfffffff8) + snapshot.digest(group) + lex.unit(lex.unit(group, text, leaf, split))
        refusals.append((raw, f"E{error:03} main:{site} "))
    for main, site in [
        (b"  drop p\n  drop p", 2),
        (b"  let q = p\n  drop q\n  drop p", 3),
        (b"  drop p\n  try send p 42", 2),
        (b"  if true then {\n    drop p\n    return\n  }\n  drop p", 2),
        (b"  for _ in 0..2 { drop p }", 1),
        (b"  for _ in 0..({\n    drop p\n    2\n  }) { }", 1),
        (b"  return\n  let tx, _ = channel int\n  select {\n    default => drop p\n"
         b"    send tx {\n      drop p\n      1\n    } _ => { }\n  }", 3),
    ]:
        body = b"{\n" + main + b"\n}" if b"\n" in main else b"{ " + main.strip() + b" }"
        text = b"\x01fn main p wchan int = " + body + b"\n"
        group = b"\x04" + struct.pack("<I", 1) + b"main\0" + snapshot.digest(text) + bytes(4)
        raw = struct.pack("<I", 0xfffffff8) + snapshot.digest(group) + lex.unit(lex.unit(group, text))
        refusals.append((raw, f"E027 main:{site} "))
    for text, why in [
        ("\n".join(chain), "cell stack capacity"),
        (f"type R = rec {fields}\nfn main = {{ let _ = R {{ {values} }} }}", "constructor capacity"),
        (nested, "constructor capacity"),
        ('fn f x ref arr byte = { let _ = copy { x } }\nfn main = { var a = copy "x"; f a }',
         "expected local array reference"),
    ]:
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp)
            (tree / "probe.g").write_text(text + "\n")
            root, pack, _, _ = snapshot.freeze(tree, "probe.main")
            if why in ("cell stack capacity", "constructor capacity"):
                checked = tree / "control.in"
                subprocess.run([test.BUILD / "export", "--program", tree, "probe.main", checked], check=True)
                rejected.append((checked.read_bytes(), why))
            refusals.append((struct.pack("<I", 0xfffffff8) + root + lex.unit(pack), why))

    for text, code, site in [
        ("fn main p cap prog0 = { drop p; drop p }", 27, 2),
        ("fn twice f (fn) = { f (); f () }\nfn main = { let tx, _ = channel int; twice { drop tx } }", 27, 2),
        ("fn main = { var a = buffer wchan int; let _ = a; drop a }", 27, 3),
        ("fn main = { var a = arr 2 opt wchan int; let _ = a; drop a }", 27, 3),
        (page_source + "fn main = { push rows[0].a 42; let p = page 0; trim (page 0).a; assert p.a.len == 0 }", 22, 3),
        (page_source + "fn main = { push rows[0].a 42; let v = rows[0].a[0..1]; trim (page 0).a; assert v[0] == 42 }", 22, 3),
        # The value is built in x after what x held is closed.
        ('type Own = rec n int, name str, tx wchan int\nfn next o ref opt Own, tx wchan int -> opt Own = Some Own { 1, "abc", tx }\n'
         'fn main = { let a, _ = channel int; let b, _ = channel int; var x = Some Own { 0, "abc", a }; x = next (ref x) b }', 27, 4),
        ("global a arr byte\nfn main = { a = encode 5; let v = a[0..3]; a = encode 6; assert v[0] == 5 }", 22, 3),
        ("global a arr byte\nfn set = { a = encode 6 }\n"
         "fn main = { a = encode 5; let v = a[0..3]; set (); assert v[0] == 5 }", 22, 3),
        # What a loop views stays in place until it is done.
        ("global a arr byte\nfn main = { a = encode 5; for b in a[0..3] { a = encode 6; assert b == 5 } }", 22, 2),
        ("global a arr byte\nfn main = { a = encode 5; for b in a[0..3] { if b == 5 then a = encode 6 } }", 22, 2),
        # A return in an earlier arm contributes a root just like a final expression.
        ("type Row = rec a buffer 2 int\nglobal rows arr 2 Row\nglobal more arr 2 Row\n"
         "fn page n int -> ref Row = { if n == 0 then return ref rows[0]; ref more[0] }\n"
         "fn main = { push rows[0].a 42; let v = rows[0].a[0..1]; trim (page 0).a; assert v[0] == 42 }", 22, 3),
        # The rest of the form holds a reference into the buffer that a later argument or the loop's body replaces.
        (grown + "put (ref g.m[0]) (0 + { g.m = buffer int; 1 }) }", 22, 2),
        (grown + "let r = ref g; put (ref r.m[0]) (0 + { r.m = buffer int; 1 }) }", 22, 3),
        (grown + "let r = ref g; put (ref g.m[0]) (0 + { r.m = buffer int; 1 }) }", 22, 3),
        (grown + "let r = ref g; for z in r.m[0..1] { r.m = buffer int; print z } }", 22, 3),
    ]:
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp)
            (tree / "probe.g").write_text(text + "\n")
            root, pack, _ = snapshot.source(tree, "probe.main")
            refusals.append((struct.pack("<I", 0xfffffff8) + root + lex.unit(pack), f"E{code:03} probe.main:{site} "))

    # A view of what the block itself holds or makes is refused where C
    # refuses it, and so is a part of a global that its function gives away.
    block = """global shared arr 2 byte
fn make n int -> arr byte = encode n
fn view body (fn -> str) -> int = (body ()).len
fn main = { assert (view { TAIL }) == 5 }"""
    for text, why in [
        *((block.replace("TAIL", tail), "E021 probe.main:1 ") for tail in (
            "var a = arr 24 byte; a[0] = 1; a", "let a = encode 5; a", "let a = encode 5; a[0..3]",
            "encode 5", "make 5", "{ let n = 1; let _ = n; encode 5 }",
            "let a = encode 5; if a.len == 5 then a else \"abc\"",
            "let a = make 5; if a.len == 5 then { let b = make 6; b } else a",
            "{ let n = 1; let _ = n; shared }", "if shared[0] == 0 then shared else shared",
            "let a = arr 2 byte; if a[0] == 0 then a else shared", "match 1 { 1 => encode 6; _ => encode 5 }")),
        ("global ports arr 3 opt wchan int\nfn take i int -> opt wchan int = ports[i]\n"
         "fn main = { if let _ = take 1 then assert false }", "E027 probe.take:1 "),
    ]:
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp)
            (tree / "probe.g").write_text(text + "\n")
            root, pack, _ = snapshot.source(tree, "probe.main")
            refusals.append((struct.pack("<I", 0xfffffff8) + root + lex.unit(pack), why))

    # The C compiler checks every function in the file. Reach one at
    # a time here, and expect its code and statement.
    text = Path("lang/test/err_trim_live.g").read_text()
    for site in re.findall(r"^-- expect: E022 (\w+:\d+) ", text, re.M):
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp)
            call = site.split(":")[0]
            call = {"found": "finds", "part": "sliced", "boxed": "boxes", "inplace": "places", "given_to": "given"}.get(call, call)
            (tree / "probe.g").write_text(f"{text}fn main = {{ var b = buffer C; push b C {{ 1 }}; {call} b }}\n")
            root, pack, _ = snapshot.source(tree, "probe.main")
            refusals.append((struct.pack("<I", 0xfffffff8) + root + lex.unit(pack), f"E022 probe.{site} "))

    # These rules once ran on raw source alone.
    for name, call, why in (
        ("borrow_roots", "let _ = inpair true", "E021 probe.inpair:1 "), ("holders", 'wrapped (User { "abc", 1 })', "E021 probe.wrapped:1 "),
        ("scope_temps", "let _ = elsecopy true", "E021 probe.elsecopy:1 "), ("moved", "indexed ()", "E027 probe.indexed:3 "),
        ("moved", "rebuildall ()", "E027 probe.rebuildall:2 "), ("moved", "rebuildif true", "E027 probe.rebuildif:2 "),
        ("moved", "let c, _ = channel int 1; droptext c", "E022 probe.droptext:3 "),
        ("inplace", "triedsome ()", "E013 probe.triedsome:1 "), ("inplace", "triedpick true", "E013 probe.triedpick:1 "),
    ):
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp)
            text = re.sub(r"^-- .*\n", "", Path(f"lang/test/err_{name}.g").read_text(), flags=re.M)
            (tree / "probe.g").write_text(f"{text}\nfn main = {{ {call} }}\n")
            root, pack, _ = snapshot.source(tree, "probe.main")
            refusals.append((struct.pack("<I", 0xfffffff8) + root + lex.unit(pack), why))

    # The loan forces a cross-cell layout check. A valid first field
    # must not hide the local-only type of the second.
    with tempfile.TemporaryDirectory() as tmp:
        tree = Path(tmp)
        (tree / "probe.g").write_text("""type Local = rec m cap Memory, any opt cap Any
fn main = {
  let tx, rx = channel Local 1
  let m = try memcreate 4096
  try send tx Local { lend m, None }
  drop rx
}
""")
        root, pack, _ = snapshot.source(tree, "probe.main")
        refusals.append((struct.pack("<I", 0xfffffff8) + root + lex.unit(pack), "E025 probe.main:3 "))

    # The value lies behind two tags.
    with tempfile.TemporaryDirectory() as tmp:
        tree = Path(tmp)
        (tree / "probe.g").write_text("""type Held = rec n int, m cap Memory
fn held on bool -> opt Held = if on then Some Held { 4, try memcreate 4096 } else None
fn main = {
  let t = spawn coro held false
  let m = await t
  if m then if m then exit m.n else exit 1
}
""")
        root, pack, _ = snapshot.source(tree, "probe.main")
        refusals.append((struct.pack("<I", 0xfffffff8) + root + lex.unit(pack), "unsupported nested option"))
    # No scope releases these, so nothing can have such a name.
    nested = """type Held = rec n int, m cap Memory
fn held n int -> opt Held = if n == 0 then None else Some Held { n, try memcreate 4096 }
fn deep n int -> opt opt Held = if n == 0 then None else Some (held (n - 1))
"""
    for text in ("fn main = { let m = deep 2; assert m }",
                 "fn main = { let _ = deep 2 }",
                 "fn main = { for i in 0..2 { var m = deep i; if m then m = None } }",
                 "fn test m opt opt Held -> bool = if m then true else false\nfn main = { assert (test (deep 2)) }",
                 "fn pair -> opt opt Held, int = deep 2, 3\nfn main = { let m, n = pair (); if m then assert n == 3 }",
                 "global kept opt opt Held\nfn main = { kept = deep 2 }",
                 "fn main = { let t = spawn coro held 1; let m = await t; assert m }"):
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp)
            (tree / "probe.g").write_text(nested + text + "\n")
            root, pack, _ = snapshot.source(tree, "probe.main")
            refusals.append((struct.pack("<I", 0xfffffff8) + root + lex.unit(pack), "unsupported nested option"))

    # The SDK cannot implement a different revision of the prelude.
    with tempfile.TemporaryDirectory() as tmp:
        tree = Path(tmp)
        (tree / "probe.g").write_text("fn main = { print 42 }\n")
        (tree / "prelude.g").write_text(prelude.replace('fn printint n int = {', 'fn printint n int = { printbyte 43;'))
        root, pack, _, _ = snapshot.freeze(tree, "probe.main")
        refusals.append((struct.pack("<I", 0xfffffff8) + root + lex.unit(pack), "unsupported prelude printer"))

    # The wire representation alone does not distinguish a mutable
    # view or a larger stride. An explicit generic call cannot set
    # the width of a different, implicit call.
    for printer, body, error in [
        ("fn printbytes s slice int = { }", 'let s = "a"; print s', "unsupported printer parameter"),
        ("fn printbytes s view byte = { }", 'let s = "a"; print s', "unsupported printer parameter"),
        ("fn printint n T = { let _ = n }", "print 300; printint (byte 7)", "unsupported prelude printer"),
        ("fn printint n T = { let _ = n }", "printint (byte 7); print 300", "unsupported prelude printer"),
    ]:
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp)
            (tree / "probe.g").write_text("fn main = { " + body + " }\n")
            (tree / "prelude.g").write_text(printer + "\nfn printflush = { }\n")
            root, pack, _, _ = snapshot.freeze(tree, "probe.main")
            refusals.append((struct.pack("<I", 0xfffffff8) + root + lex.unit(pack), error))

    # The source and checked paths number some descriptors of these
    # differently. Compare whole images across stages.
    # Native G links the calls that read a root for one that only an unused
    # printer reads, and C does not.
    root, pack, _, _ = snapshot.freeze(printing, "app.plain")
    source_cases = {"printing.plain": struct.pack("<I", 0xfffffff8) + root + lex.unit(pack)}
    for name, program in (("compiler.sized", "tests.compiler.sized.main"), ("driver", "tests.compiler.main"),
                          ("rebuild", "tests.compiler.rebuild.main")):
        root, pack, _, _ = snapshot.freeze(Path("src"), program)
        source_cases[name] = struct.pack("<I", 0xfffffff8) + root + lex.unit(pack)
    with tempfile.TemporaryDirectory() as tmp:
        scalars = scalar_entries(Path(tmp))
        arguments = argument_entries(Path(tmp))
        source_cases.update(scalars)
        source_cases.update(arguments)
    # Each turn replaces a waiting task, more often than a cell has
    # coroutines. The old one must be canceled and the new one must run.
    tasks = [("task_replace_" + name, 'type R = rec n int, worker opt task int\n' + before +
              'fn work port rchan int, out wchan int, n int -> int = { var b = buffer int; push b n; '
              'if let v = recv port then try send out (v + b[0]); 0 }\n'
              'fn main = { let gate, port = channel int 1; let out, input = channel int 1; ' + first +
              'for i in 0..300 { let old = spawn coro work (clone port) (clone out) 1000; ' + store.replace("NEW", "old") +
              ' yield (); let new = spawn coro work (clone port) (clone out) i; ' + store.replace("NEW", "new") +
              ' try send gate 1; assert try recv input == i + 1 }' + last + ' }')
             for name, before, first, store, last in (
                 ("global", "global x opt task int\n", "", "x = Some NEW;", "; x = None"),
                 ("local", "", "var x = Some (spawn coro work (clone port) (clone out) 0); ", "x = Some NEW;",
                  "; assert if x then true else false"),
                 ("ref", "global x opt task int\nfn put p ref opt task int, t opt task int = { p = t }\n", "",
                  "put (ref x) (Some NEW);", ""),
                 ("record", "global x opt R\n", "", "x = Some R { i, Some NEW };", "; x = None"))]
    # A task that moved out of a name must not be canceled there.
    work = ('fn work port rchan int, out wchan int, n int -> int = { var b = buffer int; push b n; '
            'if let v = recv port then try send out (v + b[0]); 0 }\n')
    tasks.append(("task_moves", work +
                  'global x opt task int\nfn same v opt task int -> opt task int = v\n'
                  'fn pair v opt task int, n int -> opt task int, int = v, n\n'
                  'fn put p ref opt task int, t opt task int = { p = t }\n'
                  'fn late port rchan int, out wchan int, n int -> opt task int = { '
                  'let t = Some (spawn coro work port out n); yield (); t }\n'
                  'fn main = { let gate, port = channel int 1; let out, input = channel int 1; '
                  'for i in 0..300 { var a = late (clone port) (clone out) i; a = same a; a = a; let b, n = pair a i; '
                  'a = None; var c = b; if let t = c then put (ref x) (Some t); c = None; yield (); '
                  'try send gate 1; assert try recv input == n + 1; assert if a then false else true }; x = None }'))
    # A record that holds a ref to an option does not take what the option owns.
    tasks.append(("option_borrow", work + 'type One = rec p ref opt task int\n'
                  'type Two = rec n int, p ref opt task int\ntype C = rec n int, tx wchan int, s str\n'
                  'type Three = rec n int, p ref opt C\nfn look p ref opt task int = { }\nfn see p ref opt C = { }\n'
                  'fn main = { let gate, port = channel int 1; let out, input = channel int 1; for i in 0..150 { '
                  'var x = Some (spawn coro work (clone port) (clone out) i); yield (); let a = One { ref x }; '
                  'look a.p; let b = Two { i, ref x }; look b.p; yield (); try send gate 1; '
                  'assert try recv input == i + 1; assert if x then true else false; '
                  'let tx, rx = channel int 1; var y = Some C { i, tx, "abc" }; let c = Three { i, ref y }; see c.p; '
                  'assert if y then true else false; y = None; if let _ = recv rx then panic "open" } }'))
    # A ref writes to the name itself. Match and a field give up a task.
    tasks.append(("task_places", work + 'type R = rec n int, worker opt task int\n'
                  'fn none -> opt task int = None\n'
                  'fn put p ref opt task int, t opt task int = { p = t }\n'
                  'fn look p ref opt task int -> bool = true\n'
                  'fn take r ref R -> opt task int, int = r.worker, r.n\n'
                  'fn main = { let gate, port = channel int 1; let out, input = channel int 1; '
                  'for i in 0..300 { var x = none (); put (ref x) (Some (spawn coro work (clone port) (clone out) 1000)); '
                  'yield (); assert look (ref x); assert if x then true else false; put (ref x) None; assert if x then false else true; '
                  'let p = ref x; p = Some (spawn coro work (clone port) (clone out) i); yield (); '
                  'var y = none (); match x { Some t => y = Some t; None => panic "lost" }; '
                  'var r = R { i, y }; y = None; match r.worker { None => panic "lost"; _ => { } }; let z, n = take (ref r); r.worker = None; yield (); '
                  'try send gate 1; assert try recv input == n + 1; assert if z then true else false } }'))
    # An optional record with a string keeps its value in a data stack.
    tasks.append(("task_replace_text", work + 'type R = rec n int, worker opt task int, text str\n'
                  'global x opt R\nfn make port rchan int, out wchan int, n int -> opt R = '
                  'Some R { n, Some (spawn coro work port out n), "abc" }\n'
                  'fn put p ref opt R, port rchan int, out wchan int, n int = { p = make port out n }\n'
                  'fn main = { let gate, port = channel int 1; let out, input = channel int 1; '
                  'for i in 0..150 { x = make (clone port) (clone out) 1000; yield (); '
                  'put (ref x) (clone port) (clone out) 1000; yield (); '
                  'var y = make (clone port) (clone out) 1000; yield (); y = None; x = None; '
                  'y = make (clone port) (clone out) i; yield (); try send gate 1; '
                  'assert try recv input == i + 1; if y then { }; '
                  'let t = Some (spawn coro work (clone port) (clone out) i); let q = R { i, t, "abc" }; yield (); '
                  'try send gate 1; assert try recv input == q.n + 1 } }'))
    # The record is built apart from the option that it goes into.
    tasks.append(("option_wraps", 'type C = rec n int, text str\nfn make n int -> opt C = Some C { n, "abc" }\n'
                  'global g opt C\nfn main = { for i in 0..20 { var x = make 2; x = C { i, "wxyz" }; g = C { i, "wxyz" }; '
                  'if let c = x then assert c.n == i && c.text.len == 4 else panic "none"; '
                  'if let c = g then assert c.n == i && c.text.len == 4 else panic "none" } }'))
    # An option built in its place is None if its value leaves. The C build
    # leaks the next owner there, or closes the last one twice.
    tasks.append(("option_leaves", Path("tests/compiler/option_leaves.g").read_text()))
    # The C build leaks most of the owners in these.
    tasks.append(("exits_calls", exits.program(exits.CALLS)))
    tasks.append(("exits_computed", exits.program(exits.COMPUTED)))
    tasks.append(("exits_fields", exits.program(exits.FIELDS)))
    tasks.append(("exits_renewed", exits.program(exits.RENEWED)))
    tasks.append(("exits_unreached", exits.program(exits.UNREACHED)))
    # Match lowers the channel placement differently and the checked
    # exporter cannot describe a byte enum in a packed record. The routes
    # describe different types for a record that goes to a program. The
    # exporter ends an unnamed value with its statement, not its arm,
    # copies a record that a block ends in before one of its fields is read,
    # and empties a record before it reads the field that replaces the old
    # one's.
    for name, text in [
        ("grow_arm", "fn main = if true then let _ = buffer int else let _ = buffer int"),
        ("match_cell", 'fn child tx wchan int = { try send tx 42 }\n'
                       'fn main = { let tx, rx = channel int; match Some tx { Some out => { '
                       'let c = try spawn cell child out; assert try recv rx == 42; try await c }; None => {} } }'),
        ("block_field", "type Row = rec n int, xs buffer int\n"
                        "fn last xs view int, n int -> int = { xs[xs.len - 1] = n; n }\n"
                        "fn main = { var xs = buffer int; push xs 1; push xs 2; var r = Row { 0, xs }\n"
                        '  for x in { print "block "; r }.xs { print x " " (last r.xs (x + 20)) " " }\n'
                        '  print r.xs[1] "\\n" }'),
        ("packed_byte", 'type Flag = enum#byte First#2 | Last#255\n'
                        'type Reply = rec data str, mode Flag, out wchan int\n'
                        'fn main = { let tx, rx = channel Reply 1; let out, input = channel int 1; '
                        'try send tx Reply { "abc", Last, out }; let r = try recv rx; assert r.mode == Last; '
                        'try send r.out r.data.len; assert try recv input == 3 }'),
        ("kept_channels", Path("tests/compiler/kept_channels.g").read_text()),
        ("followed_channels", Path("tests/compiler/followed_channels.g").read_text()),
        ("narrowed_handles", Path("tests/compiler/narrowed_handles.g").read_text()),
        ("global_record_copy", Path("tests/compiler/global_record.g").read_text()),
        ("one_stack", Path("tests/compiler/one_stack.g").read_text()),
        ("source_stacks", Path("tests/compiler/source_stacks.g").read_text()),
        ("select_values", Path("tests/compiler/select_values.g").read_text()),
        # One call gives all 64 stacks back.
        ("all_stacks", "fn fill n int -> buffer int = { var b = buffer int; push b n; b }\n"
                       "fn main = for i in 0..3 { if i >= 0 then { print i; continue }; " +
                       "; ".join(f"let a{i} = fill {i}" for i in range(64)) + "; assert 0 < " +
                       " + ".join(f"a{i}[0]" for i in range(64)) + " }"),
        ("global_record_init", Path("tests/compiler/global_record_init.g").read_text()),
        ("handle_buffer", Path("tests/compiler/handle_buffer.g").read_text()),
        ("return_choices", Path("tests/compiler/return_choices.g").read_text()),
        ("kept_values", Path("tests/compiler/kept_values.g").read_text()),
        ("never_arm", Path("tests/compiler/never_arm.g").read_text()),
        ("inline_returns", Path("tests/compiler/inline_returns.g").read_text()),
        ("build_early_results", Path("lang/test/build_early_results.g").read_text()),
        ("build_init_values", Path("lang/test/build_init_values.g").read_text()),
        ("build_slice_elements", Path("lang/test/build_slice_elements.g").read_text()),
        ("build_task_message", Path("lang/test/build_task_message.g").read_text()),
        ("mixed_drop", Path("tests/compiler/mixed_drop.g").read_text()),
        ("release_order", Path("tests/compiler/release_order.g").read_text()),
        ("match_records", Path("tests/compiler/match_records.g").read_text()),
        ("held_arrays", Path("tests/compiler/held_arrays.g").read_text()),
        ("packet_channel", Path("tests/compiler/packet_channel.g").read_text()),
        ("child_records", Path("tests/compiler/child_records.g").read_text()),
        ("held_links", Path("tests/compiler/held_links.g").read_text()),
        ("startup_tasks", Path("tests/compiler/startup_tasks.g").read_text()),
        ("entry_again", Path("tests/compiler/entry_again.g").read_text()),
        ("block_results", Path("tests/compiler/block_results.g").read_text()),
        ("global_sequences", Path("tests/compiler/global_sequences.g").read_text()),
        ("taken_elements", Path("tests/compiler/taken_elements.g").read_text()),
        ("child_objects", Path("tests/compiler/child_objects.g").read_text()),
        ("replaced_arrays", Path("tests/compiler/replaced_arrays.g").read_text()),
        ("branch_encodes", Path("tests/compiler/branch_encodes.g").read_text()),
        ("refined", Path("tests/compiler/refined.g").read_text()),
        # Checks that always fail where they stand, and what follows from them.
        ("certain_assert", "fn f n int -> int = { if n > 3 then { assert n < 3 }; n }\nfn main = { print (f 7) }"),
        ("certain_range", "fn f n i32 -> u16 = u16 (n % 4 - 10) >> 1\nfn main = { print (f 7) }"),
        ("certain_index", "fn f n int -> int = { var a = arr 4 int; a[1] = n; let k = 7; a[k] }\nfn main = { print (f 5) }"),
        ("certain_step", "fn f n u64 -> u64 = { let v = n % 1 - 0x7fffffffffffffff; if n < v then { var i = u64 0; while i < 100 { i = i + n }; return i }; v }\nfn main = { print (f 7) }"),
        ("certain_overflow", "fn f n byte -> u64 = { let v = u64 (n % 100) - 256; v ^ 1 }\nfn main = { print (f 7) }"),
        ("inlined_values", Path("tests/compiler/inlined_values.g").read_text()),
        ("deep_arrays", Path("tests/compiler/deep_arrays.g").read_text()),
        ("operand_owners", Path("tests/compiler/operand_owners.g").read_text()),
        ("field_order", Path("tests/compiler/field_order.g").read_text()),
        ("turns", Path("tests/compiler/turns.g").read_text()),
        ("closed_readers", Path("tests/compiler/closed_readers.g").read_text()),
        ("closed_writers", Path("tests/compiler/closed_writers.g").read_text()),
        ("rebuilt_records", Path("tests/compiler/rebuilt_records.g").read_text()),
        ("left_records", Path("tests/compiler/left_records.g").read_text()),
        ("sized_order", 'type E = rec id u16, body arr byte\n'
                        'fn main = { let tx, rx = channel E 1; var e = E { 42, copy "hi" }; '
                        'select { send tx e ok => assert ok; until { e = E { 7, copy "other" }; '
                        'monotime () + 1000000000 } => panic "timeout" }; let v = try recv rx; '
                        'assert v.id == 42 && v.body.len == 2 && e.id == 7 }'),
        ("replaced_records", Path("tests/compiler/replaced_records.g").read_text()),
        ("replaced_owners", Path("tests/compiler/replaced_owners.g").read_text()),
        ("tried_records", Path("tests/compiler/tried_records.g").read_text()),
        ("held_references", Path("tests/compiler/held_references.g").read_text()),
        ("followed_links", Path("tests/compiler/followed_links.g").read_text()),
        ("borrowed_arrays", Path("tests/compiler/borrowed_arrays.g").read_text()),
        *tasks,
    ]:
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp)
            (tree / "probe.g").write_text(text + "\n")
            (tree / "prelude.g").write_text(prelude)
            if name in ("packet_channel", "closed_readers"):
                (tree / "std").mkdir()
                (tree / "std/mailbox.g").write_bytes(Path("src/std/mailbox.g").read_bytes())
            root, pack, _, _ = snapshot.freeze(tree, "probe.main")
            source_cases[name] = struct.pack("<I", 0xfffffff8) + root + lex.unit(pack)
    # A receive straight into a global has no place for this record yet.
    # It must not become the description that a select gives before it waits.
    with tempfile.TemporaryDirectory() as tmp:
        tree = Path(tmp)
        (tree / "probe.g").write_text("type Hold = rec text str, n int\n"
                                      "global kept opt Hold\n"
                                      "fn main = {\n"
                                      "  let tx, rx = channel Hold 1\n"
                                      "  try send tx Hold { \"abc\", 7 }\n"
                                      "  kept = recv rx\n"
                                      "  assert (try kept).n == 7\n"
                                      "}\n")
        (tree / "prelude.g").write_text(prelude)
        root, pack, _, _ = snapshot.freeze(tree, "probe.main")
        refusals.append((struct.pack("<I", 0xfffffff8) + root + lex.unit(pack), "packed destination capacity"))
    # The checked exporter takes its stack numbers from the C compiler.
    # Only a program built from source runs on the ones native G assigns.
    for name in ("held_stacks", "select_malformed", "await_results", "await_numbers", "keep_slices"):
        root, pack, _, _ = snapshot.freeze(Path("src"), f"tests.{name}.main")
        source_cases[name] = struct.pack("<I", 0xfffffff8) + root + lex.unit(pack)
    expected = {}

    def control(peer):
        for target, sdk, page in profiles:
            for checked, why in rejected:
                linker.link(peer, target, checked, sdk, page, error=why)
        for name, (_, checked) in cases.items():
            for target, sdk, page in profiles:
                expected[name, target] = linker.link(peer, target, checked, sdk, page, writer=name in stored or name == "child_store")

    test.session(control)
    images = {}
    diagnostics = {}

    def check(peer, matches=operator.eq):
        own = RELEASES | DIFFERENT
        assert own <= set(cases), own - set(cases)
        for name, (request, _) in cases.items():
            for target, sdk, page in profiles:
                data = request + target + lex.unit(page) + sdk
                actual = test.exchange(peer, data, linker.PROGRAM_MAX)
                if name in own:
                    assert expected[name, target] != actual, (name, target, "matches again")
                else:
                    assert matches(expected[name, target], actual), (name, target)
                assert images.setdefault((name, target), actual) == actual, (name, target)
        # The final literal starts beyond the first 2 MiB of the program.
        # Compare scanners directly and execute the load on each profile.
        for target, sdk, page in profiles:
            data = large + target + lex.unit(page) + sdk
            actual = test.exchange(peer, data, linker.PROGRAM_MAX)
            first = images.setdefault(("large", target), actual)
            assert len(actual) > 2**21 and actual == first
            for name, request in source_cases.items():
                actual = test.exchange(peer, request + target + lex.unit(page) + sdk, linker.PROGRAM_MAX)
                assert actual and images.setdefault((name, target), actual) == actual, (name, target)
        for i, (raw, error) in enumerate(refusals):
            for target, sdk, page in profiles:
                why = test.exchange(peer, raw + target + lex.unit(page) + sdk, 0, error)
                assert diagnostics.setdefault((i, target), why) == why, (i, why)
        test.exchange(peer, request[:-1], 0, "short source pack")
        test.exchange(peer, request + target, 0, "invalid application support")
        print(len(images), "complete application images,", len(RELEASES | DIFFERENT), "that differ on purpose")

    scanners(check)
    for name in ("bound", "generic", "program"):
        del cases["printing." + name]
    del source_cases["printing.plain"]
    # Each sequence keeps the same program path on its own disk.
    # Cross the compiler boundary in both directions during migration.
    suite.OUT.mkdir(exist_ok=True)
    # Run the C build of each. The native image built from source has to
    # print the same lines below. The exporter has no form for the first three
    # or for deep_arrays.
    controls = {}
    for name in ("packet_channel", "child_records", "closed_readers", "held_arrays", "held_links", "startup_tasks", "entry_again",
                 "block_results", "branch_encodes", "refined",
                 "global_sequences", "taken_elements", "child_objects",
                 "replaced_arrays", "rebuilt_records", "deep_arrays", "operand_owners", "field_order",
                 "held_references", "followed_links", "borrowed_arrays"):
        path = Path(f"tests/compiler/{name}.g")
        obj = suite.OUT / (name + ".control.o")
        with obj.with_suffix(".c").open("wb") as f:
            subprocess.run(["_build/lang", "build", path], stdout=f, check=True)
        controls[name] = suite.markers(path, "run")
        suite.observe(hello.link(obj, control=True), controls[name])
    target = profiles[0][0]
    receiver = model_dir / (catalog.PROMOTION + ".bin")
    receiver.write_bytes(images["channel_promotion", target])
    catalog.promotion(model_dir, ("",))
    del cases["channel_promotion"]
    (model_dir / (catalog.FIRST + ".bin")).write_bytes(images[catalog.FIRST, target])
    catalog.first_device(model_dir, ("",))
    del cases[catalog.FIRST]
    (model_dir / (catalog.LOANS + ".bin")).write_bytes(images[catalog.LOANS, target])
    catalog.display_loans(model_dir, ("",))
    del cases[catalog.LOANS]
    for name in stored:
        (model_dir / name).write_bytes(images[name, target])
        (model_dir / (name + ".checked")).write_bytes(expected[name, target])
        del cases[name]
    for name, lines in (("counter", ["counter: 1", "counter: 2"]),
                        ("settings", ["settings: start 1, brush.size 0.5", "settings: start 2, brush.size 1.0"])):
        suite.sequence([model_dir / name] * 2, [(line,) for line in lines])
    for old, new in (("", ".checked"), (".checked", "")):
        suite.sequence([model_dir / ("records" + suffix) for suffix in (old, new)], [("staged",), ("mapped",)])
        suite.sequence([model_dir / ("grow_lost" + suffix) for suffix in (old, new)],
                       [("grow_lost: read back 0, committed 100000, then 500000 without commit",),
                        ("grow_lost: read back 100000, committed 200000, then 600000 without commit",)])
        series = suite.SCENARIOS["user"]
        suite.sequence([model_dir / (name + (old if name == "user_old" else new)) for name, _ in series],
                       [lines for _, lines in series])
    print("persistent restart and both migration orders passed")
    # The model tests supply their own Mac image and disposable store.
    for program in models.MAINS:
        for prefix in ("src.", "model."):
            name = prefix + program
            binary = model_dir / (name + ".bin")
            binary.write_bytes(images[name, profiles[0][0]])
            models.run(name, binary, model_dir)
            del cases[name]
        print(program, "missing model refusal and fixture run passed")

    # Supply real first messages to the source-built receivers.
    with tempfile.TemporaryDirectory(dir=runtime.NATIVE) as tmp:
        home = Path(tmp).relative_to(Path.cwd())
        caller = home / "caller.bin"
        caller.write_bytes(images["caller", profiles[0][0]])
        child = home / "record.bin"
        child.write_bytes(images["record_entry", profiles[0][0]])
        scalar_bins = []
        for name in scalars:
            path = home / (name + ".bin")
            path.write_bytes(images[name, profiles[0][0]])
            scalar_bins.append(path)
            del source_cases[name]
        for parent, *children in ([caller, child], scalar_bins):
            choice = catalog.selection(parent, *children)
            log = subprocess.check_output(["./run.sh", "incognito=1", choice, parent],
                                          text=True, stderr=subprocess.STDOUT, timeout=90)
            assert "cell 0: exit 0:" in log and ": fault:" not in log, log[-1800:]
            assert log.count("spawned by cell 0") == len(children), log[-1800:]
        del cases["caller"], cases["record_entry"], cases["nested_entry"]
        print("record and scalar entries passed")
        # Run the source-built driver and its per-request compiler cell.
        driver = home / "driver.bin"
        driver.write_bytes(images["driver", profiles[0][0]])

        def rebuild(peer):
            for target, sdk, page in profiles:
                binary = linker.link(peer, target, cases["hello"][1], sdk, page)
                assert binary == expected["hello", target]

        test.session(rebuild, parent=driver, batch=True)
        del source_cases["driver"]
        print("source-built driver linked hello on both profiles")
        # A cell of this image compiles a whole program for each request.
        worker = home / "rebuild.bin"
        worker.write_bytes(images["rebuild", profiles[0][0]])
        parent = Path("_build/tests/compiler/bootstrap.g.bin")
        choice = subprocess.check_output(["python3", "tools/selection.py", "0", parent, "--bind",
                                          f"tests.compiler.rebuild.main={worker}", "--fixture", worker], text=True)

        def recompile(peer):
            body = cases["hello"][1]
            for target, sdk, page in profiles:
                sizes = struct.pack("<III56x", len(body), len(page), len(sdk))
                request = target + bytes([1, 0]) + sizes + body + page + sdk
                assert test.exchange(peer, request, linker.PROGRAM_MAX) == expected["hello", target]

        log = test.session(recompile, parent=parent, batch=True, selection=choice.strip())
        size = worker.stat().st_size
        assert log.count(f"#0, {size} bytes".encode()) == len(profiles), log[-1800:]
        del source_cases["rebuild"]
        print("source-built compiler cell built hello on both profiles")
        # The worker receives Memory and a reply channel in one record.
        caller = home / "job_caller.bin"
        caller.write_bytes(images["job_caller", profiles[0][0]])
        child = home / "job.bin"
        child.write_bytes(images["job", profiles[0][0]])
        control_job = Path("_build/tests/compiler/job.g.bin")
        bound = subprocess.check_output(["python3", "tools/selection.py", "0", control_job,
                                         "--bind", f"tests.compiler.job.worker={child}", "--fixture", child], text=True)
        for binary, choice in ((control_job, bound), (caller, catalog.selection(caller, child))):
            log = subprocess.check_output(["./run.sh", "incognito=1", choice.strip(), binary],
                                          text=True, stderr=subprocess.STDOUT, timeout=90)
            assert "job: memory and reply passed" in log and ": fault:" not in log, log[-1800:]
            assert "cell 0: exit 0:" in log and "cell 1: exit 0:" in log, log[-1800:]
        del cases["job"], cases["job_caller"], cases["funded_parent"]
        print("job entry passed")
        argument_runs(home, arguments, images, profiles[0][0])
        for name in arguments:
            del source_cases[name]
        print("program arguments passed between both compilers")
        # The guest compiler itself needs a Source job, so its image is not
        # run. Exercise its reply path with a peer.
        del cases["guest"]
        packets = home / "packets.bin"
        packets.write_bytes(images["compiler.packets", profiles[0][0]])
        del cases["compiler.packets"]
        for name in ("split_share", "split_saved", "split_raw", "split_raw_clone", "split_raw_return", "compiler.counted"):
            sender = home / "share.bin"
            sender.write_bytes(images[name, profiles[0][0]])
            for receiver in ("_build/tests/compiler/packets.g.bin", packets):
                log = subprocess.check_output(["./run.sh", "incognito=1", sender, receiver],
                                              text=True, stderr=subprocess.STDOUT, timeout=90)
                assert ": fault:" not in log and "cell 0: exit 0:" in log and "cell 1: exit 0:" in log, log[-1800:]
                if name == "compiler.counted":
                    assert "counted: 42" in log, log[-1800:]
            del cases[name]
            print("shared Memory reply passed", name)
    # Byte entry points require a first message. Bind the native
    # scanner's image under its checked identity in the entry suite.
    with tempfile.TemporaryDirectory(dir=runtime.NATIVE) as tmp:
        home = Path(tmp).relative_to(Path.cwd())
        caller = Path("_build/tests/entry.g.bin")
        child = home / "bytes.bin"
        child.write_bytes(images["entry_bytes", profiles[0][0]])
        worker = home / "worker.bin"
        worker.write_bytes(images["worker", profiles[0][0]])
        choice = subprocess.check_output(["python3", "tools/selection.py", "0", caller,
                                          "--bind", f"tests.entry.worker={worker}", "--fixture", worker,
                                          "--bind", f"tests.entry_bytes.main={child}", "--fixture", child], text=True)
        log = subprocess.check_output(["./run.sh", "incognito=1", choice.strip(), caller],
                                      text=True, stderr=subprocess.STDOUT, timeout=90)
        assert "entry: three workers and empty entry passed" in log and ": fault:" not in log, log[-1800:]
        assert "cell 0: exit 0:" in log, log[-1800:]
        del cases["entry_bytes"], cases["named_bytes"], cases["worker"]
        print("byte entry and record receive passed")
    # A typed entry needs another cell at startup. Exercise explicit
    # release, fallthrough and an early return with a real endpoint.
    with tempfile.TemporaryDirectory(dir=runtime.NATIVE) as tmp:
        for left, right in peers:
            paths = [Path(tmp).relative_to(Path.cwd()) / f"peer{i}.bin" for i in range(2)]
            for path, name in zip(paths, (left, right)):
                path.write_bytes(images[name, profiles[0][0]])
            log = subprocess.check_output(["./run.sh", "incognito=1", *paths],
                                          text=True, stderr=subprocess.STDOUT, timeout=90)
            assert "bedrock: boot channel:" in log and ": fault:" not in log, log[-1600:]
            assert all(f"bedrock: cell {i}: exit 0:" in log for i in range(2)), log[-1600:]
            if left == "ask":
                assert "ask: ok" in log and "answer: 3 requests answered" in log, log[-1600:]
            if left == "compiler.grants":
                assert "grants: GPU" in log and "grants: conversation" in log, log[-1600:]
            print("typed entry passed", left, right)
            for name in set((left, right)):
                del cases[name]
    with tempfile.TemporaryDirectory(dir=runtime.NATIVE) as tmp:
        with runtime.instance(Path(tmp)) as (_, console, garden, _, push):
            def expect(start, name, text):
                runtime.wait(lambda: text in console.read_bytes()[start:].replace(b"\r\n", b"\n"), name)

            for target, _, page in profiles:
                push(page)
                output = {"print_return": b"first", "output": b"direct\nagain\n", "batch": b"batched\n",
                          "build_global_empty": b"1 0 0 1\n",
                          "build_type_names": b"parts 7 1 2 3 true 4\nwords 5 6 7 8\nlong 1 8 9 2 9 11\ndeep 1 1 0\n",
                          "build_fixed": b"3\n3 1 6.0 1 0 0.0 1.0 0.0 60 30 4 6 true\n30 4 2 -3 255 0\n",
                          "array_ref_print": b"ABAB", "array_forward": b"AB2",
                          "trim_after_print": b"A1",
                          "child": b"child: 42\n", "child_args": b"arguments: 42\n",
                          "kept_channels": b"kept: true true 42\nawaited: 1 2 3\nselected: 5 6 7 true\n",
                          "followed_channels": "".join(line + "\n" for line in suite.markers(Path("tests/compiler/followed_channels.g"), "run")).encode(),
                          "narrowed_handles": "".join(line + "\n" for line in suite.markers(Path("tests/compiler/narrowed_handles.g"), "run")).encode(),
                          "global_record_copy": b"record: 1 7 5, 2 7 1\n",
                          "one_stack": b"one stack\n", "source_stacks": b"source stacks\n", "all_stacks": b"012",
                          "select_values": "".join(line + "\n" for line in suite.markers(Path("tests/compiler/select_values.g"), "run")).encode(),
                          "global_record_init": b"changed 9 past fifteen bytes, given 8 past fifteen bytes\nmore 40\n",
                          "handle_buffer": b"passed on 3 5 19 32\nchosen 3 2 53 5 4\nset 4 2 4 7 17\nglobals 6 1 6\nreplaced 4\nread 160003\n"
                                           b"1318 2427 1338 2447 1348 35512000\n",
                          "return_choices": b"56 7 8\n61 63 7 past fifteen bytes\n5 1\n",
                          "kept_values": "\n".join(suite.markers(Path("tests/compiler/kept_values.g"), "run")).encode(),
                          "block_field": b"block 1 21 21 41 41\n",
                          "never_arm": b"11 1\n12 1\n12 1\n12 1\n13 1\n14 1\n15 1\n16 1\n16 1\n17 1\n18 1\n",
                          "inline_returns": b"inline: 4 12 6\n"
                                            b"1 written 5002 5033 5002, by view 6002 6033 6002 left 102\n"
                                            b"1 beside a ref 81028002, a view 1029002, itself 11021302\n"
                                            b"1 a record 710204 710225, beside a ref 1602150225, itself 1402150250\n"
                                            b"1 texts 706, by view 1006 all changed one to this\n"
                                            b"1 in a chain 5033, before a push 102210133\n"
                                            b"1 chosen 410221210221, returned 100 left 210221\n"
                                            b"2 written 5002 5033 5002, by view 6002 6033 6002 left 102\n"
                                            b"2 beside a ref 81028002, a view 1029002, itself 11021302\n"
                                            b"2 a record 710225 710225, beside a ref 1602150225, itself 1402150250\n"
                                            b"2 texts 706, by view 1006 all changed one to this\n"
                                            b"2 in a chain 5033, before a push 102220233\n"
                                            b"2 chosen 41020233, returned 4102220233 left 220222\n"
                                            b"4 written 5004 5044 5002, by view 6004 6044 6002 left 102\n"
                                            b"4 beside a ref 81048002, a view 4049002, itself 11041304\n"
                                            b"4 a record 710524 710225, beside a ref 1602150225, itself 1402150250\n"
                                            b"4 texts 701, by view 1001 all changed one to this\n"
                                            b"4 in a chain 5044, before a push 404240444\n"
                                            b"4 chosen 4104240224, returned 4133240224 left 240224\n",
                          "match_records": b"1300 1300 1200 1300\n1200 1300 1300 closed\n",
                          "inlined_values": b"to a task 13 left 7, of a fixed record 5 left 1, then 13 left 8, its text A3 left Z\n",
                          "turns": b"turns: ok\n",
                          "closed_writers": b"closed writers: ok\n",
                          "task_frames": b"task frames: 42\n", "nested_drop": b"nested drop: ok\n",
                          "stack_sizes": b"stack sizes: ok\n",
                          "left_records": b"closed " * 20 + b"loops 20000 2500\n",
                          "replaced_records": b"from a call 3:1234, a call with a block 4:1234, itself 5:1234, through a reference 2:1234, a global 6:1234\n"
                                              b"grown to 104 ending 99, emptied to 0\n"
                                              b"2 a text past fifteen bytes, part text, its part ex\n"
                                              b"an enum's 3 ending 2\na pair 1 2 beside 2\n"
                                              b"handles 4096 8192 4, a global's 8192 12288 2\n",
                          "replaced_owners": "".join(line + "\n" for line in suite.markers(Path("tests/compiler/replaced_owners.g"), "run")).encode(),
                          "tried_records": "".join(line + "\n" for line in suite.markers(Path("tests/compiler/tried_records.g"), "run")).encode(),
                          "build_blocks": b"2 2.5 206 6 3.5 30 -1 5 1\n",
                          "build_names": b"2 2.5 101 13 6 8 12 7\n",
                          "select_words": b"words: 42\n", "compiler.multi": b"multi: ok\n",
                          "channel_private": b"channel_private: ok\n",
                          "queued_wait": b"queued_wait: ok\n",
                          "select_malformed": b"select_malformed: bool record handle text points bytes end word watched answers queued shared floods beside packets\n",
                          "compiler.sized": b"typed queues: 42\n",
                          "held_stacks": b"stacks: held\n",
                          "await_results": b"".join(
                              b"await_results: " + part + b"\n"
                              for part in (b"forms", b"timing", b"choices", b"tuples", b"sources", b"borrows",
                                           b"owners", b"discarded", b"canceled", b"races", b"crowded", b"ok")),
                          "await_numbers": "".join(
                              line + "\n" for line in suite.markers(Path("src/tests/await_numbers.g"), "run")).encode(),
                          "keep_slices": b"keep_slices: ok\n",
                          **{name: "".join(
                              line + "\n" for line in suite.markers(Path(f"lang/test/{name}.g"), "run")).encode()
                             for name in ("build_early_results", "build_init_values", "build_slice_elements",
                                          "build_task_message")},
                          **{name: "".join(
                              line + "\n" for line in suite.markers(Path(f"tests/compiler/{name}.g"), "run")).encode()
                             for name in ("mixed_drop", "release_order")},
                          "lend": b"lend: ok\n",
                          "channel_cancel": b"channel_cancel: ok\n",
                          "ride_cases": b"ride_cases: ok\n",
                          "mail_batch": b"mail_batch: checked inputs and each buffered, pending, full and closed send\n",
                          "build_select": b"select: default\nselect: recv 1\nselect: send\nselect: value 2\nselect: ok\n",
                          "build_until": b"until: ok\n",
                          "build_co": b"co: 6 9\nco: 30\nco: canceled\nco: 4\nco: ok\n",
                          "build_chan": b"chan: ok\n", "build_co_tags": b"co_tags: 32895\n",
                          "build_move": b"3 0 1 2 6 0",
                          "build_buffer": b"5000 12497500 1 4999\n3 0 2 1\n2 1 30\n7 1 2\n2",
                          "build_trim": b"3 0 2\n3 c 2 ab 0 1",
                          "build_trim_return": b"trim ok\n", "build_lend_some": b"wrap ok\n",
                          "build_replace_handle": b"replaced: 1 5 9\n",
                          "build_arr": b"hello 5 ell 3\nHELLO\n3 cd 2 hello\n13 abcabc",
                          "array_print": b"1AB2", "sequence_print": b"AB1C2", "sequence_write": b"bcd", "dead_print": b"true",
                          "opt_ref": b"7 23\n",
                          "tails": b"tails 3 100 3 9 4 9\n",
                          "tuples": b"255 -300 9\n-128 70000 33\n",
                          "grow": b"grow: ok\n", "record_append": b"record_append: ok\n",
                          "held_copy": b"bc", "memory": b"memory: ok\n",
                          "maybe_pack": b"packet: first second\n",
                          "memory_releases": b"drops preserved\n", "memory_mapped": b"4096 7 7 42\n",
                          "compiler.inventory": b"inventory: pull and cancellation\n",
                          "compiler.ssa": b"SSA seed 20261217, 10000 programs, 3056 traps, 30000 comparisons passed\n",
                          "compiler.printers": b"abc -17 250 true 1.25!\n",
                          "compiler.bytes": b"bytes 170 -1234 3.5 186 173",
                          "scrub": b"scrubbed calls passed\n", "scrub_task": b"scrub tasks: ok\n",
                          "compiler.assets": b"native assets ready\n",
                          "math": b"math: the bits of 4000 results hash to e78e842f60d4827d\n",
                          "entropy": b"entropy: bounded reads without a device grant passed\n",
                          "constantprint": b"joined!\n", "custom_literal": b"ok",
                          "mixedprint": b"int -17 byte 7 flag true float 1.25\n", "ordered": b"inner 1\nouter 2\n",
                          "fullprint": "".join(str(i) for i in range(32)).encode()}
                faults = {"enum_init": b"global later used before initialization", "asset_fault": b"assert failed", "global_fault": b"assert failed", "global_panic": b"stopped",
                          "splitbuf_growth": b"buffer grown while its element was built",
                          "splitbuf_nested": b"buffer grown while its element was built",
                          "array_ref_panic": b"A", "panic": b"panic: about to panic\npanic: the message\n",
                          "panic_probe": b"before\nprobe panic\n", "nopsite": b"assert failed",
                          "callee": b"assert failed", "fault": b"assert failed",
                          "overflow": b"overflow", "negate": b"overflow",
                          "array_bounds": b"index out of bounds", "local_bounds": b"index out of bounds",
                          "option_fail": b"try failed", "try_fail": b"try failed",
                          "bytes_bad_load": b"load out of bounds", "bytes_bad_store": b"store out of bounds",
                          "bytes_bad_blit": b"std.blit: different lengths",
                          "closed": b"send on a closed channel", "channel_closed": b"recv on a closed channel",
                          "memory_create": b"memcreate failed", "memory_map": b"map failed",
                          "memory_atomic": b"std.atomic.load misaligned",
                          "bytes_misaligned": b"std.atomic.load misaligned",
                          "bytes_bad_atomic": b"std.atomic.load out of bounds",
                          "scalar_bounds": b"index out of bounds", "fill_bounds": b"index out of bounds",
                          "counted_full": b"buffer full",
                          "badindex": b"index out of bounds", "badspan": b"slice out of bounds",
                          "nan": b"int out of range", "zero": b"division by zero", "narrow": b"i8 out of range",
                          "certain_assert": b"assert failed", "certain_range": b"u16 out of range", "certain_overflow": b"overflow", "certain_step": b"overflow",
                          "certain_index": b"index out of bounds",
                          "shift": b"shift by the width or more"}
                runs = [*cases, "large", *source_cases]
                for name in runs:
                    start = console.stat().st_size
                    # These cases have no persistent state. Reuse one label to stay within 64 pins.
                    result = garden("start", "-w", "60", push(images[name, target]), "entry")
                    if name in faults:
                        assert "faulted" in result, (name, result)
                        prefix = {"enum_init": b"current:1 ", "asset_fault": b"init:1 ", "global_fault": b"init:1 ", "global_panic": b"",
                                  "splitbuf_nested": b"main:1 ", "fill_bounds": b"fill:1 ",
                                  "certain_assert": b"f:1 ", "certain_range": b"f:1 ", "certain_overflow": b"f:1 ", "certain_step": b"f:1 ", "certain_index": b"f:4 ",
                                  "closed": b"main:4 ", "channel_closed": b"main:3 ",
                                  "memory_create": b"main:1 ", "memory_atomic": b"main:27 ",
                                  "option_fail": b"main:3 ", "try_fail": b"main:1 ",
                                  "callee": b"helper:2 ", "nopsite": b"main:3 ", "array_ref_panic": b"", "panic": b"", "panic_probe": b""}
                        if name == "memory_atomic":
                            expect(start, name, b"atomics 0 5 7 true false 9 1\norder 2 1027 4 4\n")
                        site = prefix.get(name, b"main:2 ") + faults[name]
                        expect(start, name, site)
                    else:
                        assert "exited with 0" in result, (name, result)
                        if name == "lend":
                            expect(start, name, b"duplicate:4 clone failed")
                        if name in output:
                            expect(start, name, output[name])
                        for line in controls.get(name, ()):
                            expect(start, name, line.encode() + b"\n")
                        if name == "hello":
                            runtime.wait(lambda: hello.HELLO.search(console.read_bytes()[start:].decode(
                                errors="replace").replace("\r\n", "\n")), name)
                print(len(runs) - len(faults), "normal exits and", len(faults), "fault sites passed")


if __name__ == "__main__":
    main()
