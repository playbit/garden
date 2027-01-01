"""M14 Track C. Build with the compiler cell, then run without Garden."""
from pathlib import Path
import re
import statistics
import subprocess

import app
import test

DIR = test.BUILD / "bedrock"
LEAVES = [
    ("cap_drop.g", "cap_drop x 1 1 0"),
    ("cap_stream.g", "cap_stream x 0"),
    ("clone.g", "clone_rights 3 17 64"),
    ("clone_admit.g", "clone_admit 3 1 1 0"),
    ("clone_install.g", "clone_install x 1 1"),
    ("clone_reserve.g", "clone_reserve 0 128 1 1"),
    ("endpoint_teardown.g", "endpoint_teardown x"),
    ("lookup_index.g", "lookup_index 65537 128"),
    ("lookup_match.g", "lookup_match 1 1 0 1 1"),
    ("mailbox_close.g", "mailbox_close 2 0 0 0 0 0"),
    ("mailbox_discard.g", "mailbox_discard x 0 0 0 0"),
    ("mailbox_finish.g", "mailbox_finish 1 0 0 0 0 0 1"),
    ("mailbox_reach.g", "mailbox_reach x"),
    ("mailbox_handoff.g", "mailbox_handoff x"),
    ("mailbox_unbind.g", "mailbox_unbind x 0"),
    ("object_release.g", "object_release x 1"),
]


def checked(source, call):
    # The existing checked-program exporter needs a root. Only function 2
    # reaches the object writer. The root is never emitted or linked.
    path = DIR / "input.g"
    records = {"clone_install": "Install", "cap_drop": "Drop", "cap_stream": "Stream",
               "object_release": "Release", "mailbox_discard": "Discard",
               "mailbox_reach": "Reach", "mailbox_handoff": "Handoff",
               "mailbox_unbind": "Unbind", "endpoint_teardown": "Teardown"}
    record = records.get(call.split()[0])
    setup = f"var x = {record} {{ }}\n  " if record else "let _ = "
    path.write_text(source + "\nfn main = {\n  " + setup + call + "\n}\n")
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
    wrong = checked("fn clone_reserve f u32, t u64, s int, r int -> int = 0", "clone_reserve 0 128 1 1")
    test.request(peer, target, wrong, "wrong leaf signature", mode=14)
    wrong = checked("fn clone_admit k u32, c u64, l u64, p u32 -> int = 0", "clone_admit 3 1 1 0")
    test.request(peer, target, wrong, "wrong leaf signature", mode=14)
    wrong = checked("type Install = rec generation u64\n"
                    "fn clone_install x ref Install, o u32, r u32 = { x.generation = 1 }",
                    "clone_install x 1 1")
    test.request(peer, target, wrong, "wrong leaf signature", mode=14)
    wrong = checked("type Drop = rec generation u64\n"
                    "fn cap_drop x ref Drop, i u32, r u32, q u32 = { x.generation = 0 }",
                    "cap_drop x 1 1 0")
    test.request(peer, target, wrong, "wrong leaf signature", mode=14)
    wrong = checked("type Stream = rec a u64, b u64, c u32, d u32, e u32, f i32\n"
                    "fn cap_stream x ref Stream, i u32 = { x.c = i }", "cap_stream x 0")
    test.request(peer, target, wrong, "wrong leaf signature", mode=14)
    wrong = checked("type Release = rec a u64, b u64, c u64, d int, e u32, f u32, g u32, h u32, "
                    "i u32, j u32, k u32, l u32, m u32, n u32, o u32, p u32\n"
                    "fn object_release x ref Release, i u32 = { x.e = i }", "object_release x 1")
    test.request(peer, target, wrong, "wrong leaf signature", mode=14)
    wrong = checked("type Discard = rec bits u64\n"
                    "fn mailbox_discard x ref Discard, i u32, k u32, r u32, p u32 = { x.bits = 0 }",
                    "mailbox_discard x 0 0 0 0")
    test.request(peer, target, wrong, "wrong leaf signature", mode=14)
    wrong = checked("type Reach = rec a u64, b u64, c u64, d u64, e u32, f u32, g u32, h u32, "
                    "i u32, j u32, k u32, l u32, m u32, n u32, o u32, p u32\n"
                    "fn mailbox_reach x ref Reach = { x.a = 1 }", "mailbox_reach x")
    test.request(peer, target, wrong, "wrong leaf signature", mode=14)
    wrong = checked("type Handoff = rec a u64, b int, c u32, d u32, e u32, f u32, g u32, "
                    "h u32, i u32, j u32, k u32, l u32, m u32, n u32\n"
                    "fn mailbox_handoff x ref Handoff = { x.a = 1 }", "mailbox_handoff x")
    test.request(peer, target, wrong, "wrong leaf signature", mode=14)
    wrong = checked("type Unbind = rec a u64, b int, c u32, d u32, e u32, f u32, g u32, "
                    "h u32, i u32, j u32, k u32, l u32, m u32, n u32\n"
                    "fn mailbox_unbind x ref Unbind, kind u32 = { x.d = kind }", "mailbox_unbind x 0")
    test.request(peer, target, wrong, "wrong leaf signature", mode=14)
    wrong = checked("type Teardown = rec a u64, b int, c u32, d u32, e u32, f u32, g u32, "
                    "h u32, i u32, j u32, k u32, l u32, m u32, n u32, o u32, p u32\n"
                    "fn endpoint_teardown x ref Teardown = { x.a = 1 }", "endpoint_teardown x")
    test.request(peer, target, wrong, "wrong leaf signature", mode=14)
    wrong = checked("fn mailbox_close a u32, b u32, c u32, d u32, e u32, f u64 -> int = 0",
                    "mailbox_close 2 0 0 0 0 0")
    test.request(peer, target, wrong, "wrong leaf signature", mode=14)
    wrong = checked("fn mailbox_finish a u32, b u32, c u32, d u32, e u32, f u32, g u64 -> int = 0",
                    "mailbox_finish 1 0 0 0 0 0 1")
    test.request(peer, target, wrong, "wrong leaf signature", mode=14)
    for file, call in LEAVES:
        data = checked((Path("bedrock/test") / file).read_text(), call)
        obj = test.request(peer, target, data, mode=14)
        assert obj == test.request(peer, target, data, mode=14)
        path = DIR / (call.split()[0] + ".o")
        path.write_bytes(obj)
        assert not app.llvm("nm", "-u", path)


def instructions(elf, name, tail=None):
    code = app.llvm("objdump", "-d", "--no-show-raw-insn", "--no-print-imm-hex",
                    "--disassemble-symbols=" + name, elf)
    lines = re.findall(r"^\s*[0-9a-f]+:\s+(.+)$", code, re.M)
    ops = [" ".join(line.split("//")[0].split()) for line in lines]
    # Check the sole target of a declared tail call.
    assert ops and (tail or "ret" in ops), code
    for op in ops:
        mnemonic = op.split()[0]
        if tail and mnemonic == "b" and op.endswith(f"<{tail}>"):
            continue
        if mnemonic in ("b", "cbz", "cbnz", "tbz", "tbnz") or mnemonic.startswith("b."):
            assert f"<{name}+" in op, op
    return ops


def inspect_record(ops, name, start, restore):
    # The only pointer is argument zero, kept in x8 throughout the
    # function. Accept only aligned accesses to the declared fields.
    assert ops[start] == "mov x8, x0"
    wide = 32 if name == "g_object_release" else 16
    size = 80 if name in ("g_object_release", "g_mailbox_reach") else 64
    if name == "g_endpoint_teardown":
        size = 72
    if name == "g_cap_stream":
        size = 32
    stores = []
    for i, op in enumerate(ops[start + 1:], start + 1):
        assert not re.match(r"\w+ [wx]8\b", op), op
        if "[" not in op or "[sp" in op:
            continue
        m = re.fullmatch(r"(ldr|str) ([wx])\d+, \[x8(?:, #(\d+))?\]", op)
        assert m, op
        offset = int(m[3] or 0)
        assert offset in (range(0, wide, 8) if m[2] == "x" else range(wide, size, 4)), op
        if m[1] == "str":
            stores.append(offset)
            # Other basic blocks can follow in address order. The
            # completion store itself must lead straight to return.
            if offset == 8:
                end = i + 1
                if name == "g_mailbox_discard":
                    # All exits share the same restore sequence. The
                    # symbol offset counts bytes, each instruction four.
                    jump = re.fullmatch(r"b 0x[0-9a-f]+ <g_mailbox_discard\+(0x[0-9a-f]+)>", ops[end])
                    assert jump and int(jump[1], 16) % 4 == 0, ops[end]
                    end = int(jump[1], 16) // 4
                assert ops[end:end + len(restore)] == restore, op
    # The completion word is always at offset eight.
    expected = [0, 8, 16, 20, 32, 36, 40, 44, 48, 52, 56, 60]
    if name == "g_cap_drop":
        expected.insert(4, 24)
    if name == "g_cap_stream":
        expected = [8, 8, 8, 20]
    if name == "g_object_release":
        expected = [0, 8, 16, 44, 48, 60, 64, 72]
    if name == "g_mailbox_discard":
        expected = [0, 8, 16, 16, 20, 24, 24, 28, 32, 36, 40, 48, 48]
    if name == "g_mailbox_reach":
        expected = [0, 8, 20, 20, 24, 24, 24, 24, 24, 28, 32, 36, 36, 40, 40]
    if name == "g_mailbox_handoff":
        expected = [0, 8, 24, 28, 28]
    if name == "g_mailbox_unbind":
        expected = [0, 0, 8, 16, 32, 40, 40]
    if name == "g_endpoint_teardown":
        expected = [0, 8]
    assert sorted(stores) == expected, stores


def inspect(elf, name):
    # Recheck the linked functions independently of the encoder's frame
    # estimate. Close saves x19. Discard and finish save x19 and x20.
    ops = instructions(elf, name)
    assert not any(op.split()[0] in ("bl", "blr", "br", "brk", "svc", "udf") for op in ops), ops
    frame = [op for op in ops if "sp" in op or "[" in op or op == "ret"]
    size = 0
    save, restore = [], ["ret"]
    if name in ("g_mailbox_close", "g_mailbox_discard", "g_mailbox_finish"):
        size = 32
        save = ["sub sp, sp, #32", "str x19, [sp]"]
        restore = ["ldr x19, [sp]"]
        if name != "g_mailbox_close":
            save.append("str x20, [sp, #8]")
            restore.append("ldr x20, [sp, #8]")
        save += ["str x29, [sp, #16]", "str x30, [sp, #24]", "add x29, sp, #16"]
        restore += ["ldr x29, [sp, #16]", "ldr x30, [sp, #24]", "add sp, sp, #32", "ret"]
    elif frame[0] != "ret":
        size = 16
        save = ["sub sp, sp, #16", "str x29, [sp]", "str x30, [sp, #8]", "mov x29, sp"]
        restore = ["ldr x29, [sp]", "ldr x30, [sp, #8]", "add sp, sp, #16", "ret"]
    if name in ("g_clone_install", "g_cap_drop", "g_cap_stream", "g_object_release", "g_mailbox_discard",
                "g_mailbox_reach", "g_mailbox_handoff", "g_mailbox_unbind", "g_endpoint_teardown"):
        inspect_record(ops, name, len(save), restore)
        frame = [op for op in frame if "[x8" not in op]
    assert frame == save + restore * ops.count("ret"), ops
    print(name, len(ops) * 4, "code bytes,", size, "stack bytes")


def inspect_frame(elf, name, limit, expected, tail=None):
    # Check the linked call sites against the static frame reports.
    # Invariant failures terminate the trial and never return.
    ops = instructions(elf, name, tail)
    if name in ("memset", "memcpy"):
        assert not any("sp" in op for op in ops)
        size = 0
    else:
        usage = elf.with_suffix(".su").read_text()
        match = re.search(rf":{name}\t(\d+)\tstatic$", usage, re.M)
        assert match and int(match[1]) <= limit, name
        size = int(match[1])
    if tail:
        jumps = [i for i, op in enumerate(ops) if op.startswith("b ") and op.endswith(f"<{tail}>")]
        assert len(jumps) == 1 and ops[jumps[0] - 1] == f"ldp x29, x30, [sp], #{size}", ops
    assert not any(op.split()[0] in ("br", "blr") for op in ops)
    calls = [op.split("<")[-1].strip(">") for op in ops if op.startswith("bl ")]
    if elf.name in ("reserve", "release", "discard", "reach", "unbind"):
        calls = [c for c in calls if c not in ("finish", "bug", "bedrock_die", "share_bug")]
    else:
        if name.startswith("shell_"):
            calls = [c for c in calls if c != "finish"]
        if elf.name == "clone_check":
            calls = [c for c in calls if c != "bug"]
    assert calls == expected, ops
    print(name, len(ops) * 4, "code bytes,", size, "stack bytes")


def inspect_install(elf):
    helpers = ["share_chain_left", "share_own_fits"]
    leaves = ["g_lookup_index", "g_lookup_match", "g_clone_rights", "g_clone_reserve"]
    enter = ["endpoint_enter", "holder_enter", "cell_holder_enter"]
    inspect_frame(elf, "op_cap_clone", 80,
                  ["cell_cap_grow", "cell_share", "share_room", "cap_alloc"] + enter
                  + ["object_hold", "cell_share", "cap_charge"])
    inspect_frame(elf, "share_room", 48, helpers)
    inspect_frame(elf, "cap_charge", 32, ["chain_add"])
    for name in enter + ["cell_share", "cap_alloc", "object_hold", "share_chain_left", "chain_add"]:
        inspect_frame(elf, name, 16, [])
    inspect_frame(elf, "share_own_fits", 48, [])
    for name in leaves + ["g_clone_admit", "g_clone_install"]:
        inspect(elf, name)

    if elf.name == "discard":
        # One table step. A room probe terminates the trial before growth.
        inspect_frame(elf, "cell_cap_grow", 48, helpers)
        inspect_frame(elf, "c_clone", 16, ["op_cap_clone"])
        inspect_frame(elf, "shell_clone", 176,
                      leaves + ["g_clone_admit", "share_chain_left", "g_clone_admit"]
                      + helpers * 2 + ["g_clone_reserve", "g_clone_install"] + enter + ["chain_add"])
        inspect_frame(elf, "c_stream", 96, ["c_clone", "c_close"])
        inspect_frame(elf, "shell_stream", 128,
                      ["g_cap_stream", "g_cap_stream", "shell_clone", "shell_close"])
        inspect(elf, "g_cap_stream")
        return

    # The two growth paths share the same helpers, called in sequence.
    growth = ["cap_table_grow", "chain_add"]
    inspect_frame(elf, "c_attempt", 48, ["cell_cap_grow"])
    inspect_frame(elf, "cell_cap_grow", 64, helpers + growth)
    inspect_frame(elf, "shell_attempt", 80, leaves + helpers + ["g_clone_reserve"] * 2 + growth)
    inspect_frame(elf, "c_admit", 80, ["c_attempt"] + helpers)
    inspect_frame(elf, "shell_admit", 80, ["shell_attempt", "g_clone_admit", "share_chain_left",
                                           "g_clone_admit"] + helpers)
    inspect_frame(elf, "c_install", 16, ["op_cap_clone"])
    inspect_frame(elf, "shell_install", 128,
                  ["shell_admit", "g_clone_install"] + enter + ["chain_add"])
    inspect_frame(elf, "c_drop", 64, ["drop_detach", "share_sub", "cap_drop", "object_release"])
    inspect_frame(elf, "shell_drop", 128, leaves[:2] + ["g_cap_drop", "drop_detach"])
    for name in ("share_sub", "object_release"):
        inspect_frame(elf, name, 16, [])
    inspect_frame(elf, "cap_table_grow", 64, ["memset", "memset"])
    inspect_frame(elf, "memset", 0, [])


def compare(name):
    elf = DIR / name
    assert not app.llvm("nm", "-u", elf)
    assert not re.search(r"INTERP|DYNAMIC", app.llvm("readelf", "-l", elf))
    if name in ("reach", "discard"):
        inspect_frame(elf, "reach_unreached", 80, ["memset"])
        inspect_frame(elf, "shell_reach", 176, ["memset", "g_mailbox_reach"])
        inspect_frame(elf, "memset", 0, [])
        inspect(elf, "g_mailbox_reach")
    if name in ("discard", "reserve"):
        inspect_install(elf)
        inspect_frame(elf, "drop_detach", 32, ["endpoint_leave"])
        inspect_frame(elf, "endpoint_leave", 32, ["memset"])
        inspect_frame(elf, "cap_drop", 16, [])
        inspect(elf, "g_cap_drop")
    if name == "discard":
        inspect_frame(elf, "c_close", 48,
                      ["drop_detach", "share_sub", "cap_drop", "object_release", "c_released", "c_finish"])
        inspect_frame(elf, "shell_close", 144,
                      ["g_lookup_index", "g_lookup_match", "g_cap_drop", "drop_detach",
                       "g_mailbox_close", "shell_released", "shell_finish"])
        inspect(elf, "g_mailbox_close")
        inspect_frame(elf, "c_collect", 32, ["reach_unreached", "c_finish", "c_discard"])
        inspect_frame(elf, "shell_collect", 16, ["shell_reach", "shell_handoff"])
        inspect_frame(elf, "shell_handoff", 160,
                      ["g_mailbox_handoff", "shell_finish", "shell_discard"])
        inspect(elf, "g_mailbox_handoff")
        inspect_frame(elf, "c_finish", 32, ["c_discard", "c_unbind", "c_teardown"])
        inspect_frame(elf, "shell_finish", 80,
                      ["shell_discard", "g_mailbox_finish", "shell_teardown", "shell_unbind"])
        inspect_frame(elf, "c_discard", 128, ["release_cap", "c_released"])
        inspect_frame(elf, "shell_discard", 160,
                      ["g_mailbox_discard", "release_cap", "shell_released"])
        inspect_frame(elf, "release_cap", 48, ["share_sub", "object_release"])
        inspect_frame(elf, "c_released", 48, ["object_free"])
        inspect_frame(elf, "shell_released", 64, ["g_mailbox_finish", "shell_release"])
        inspect(elf, "g_mailbox_finish")
        inspect(elf, "g_mailbox_discard")
        inspect_frame(elf, "c_unbind", 112, ["memcpy", "share_sub", "c_released", "object_release"])
        inspect_frame(elf, "shell_unbind", 192,
                      ["shell_released", "g_mailbox_unbind", "object_release", "memcpy", "share_sub"])
    elif name == "unbind":
        inspect_frame(elf, "c_unbind", 112, ["memcpy", "share_sub", "object_release"])
        inspect_frame(elf, "shell_unbind", 192,
                      ["g_mailbox_unbind", "object_release", "memcpy", "share_sub"])
    if name in ("discard", "unbind"):
        inspect_frame(elf, "memcpy", 0, [])
        inspect_frame(elf, "object_release", 16, [])
        inspect(elf, "g_mailbox_unbind")
    if name in ("discard", "release", "unbind"):
        inspect_frame(elf, "share_sub", 16, [])
    if name in ("release", "discard"):
        inspect_frame(elf, "c_teardown", 96, ["endpoint_pair_free"])
        inspect_frame(elf, "shell_teardown", 176,
                      ["g_endpoint_teardown", "shell_release"])
        inspect(elf, "g_endpoint_teardown")
        inspect_frame(elf, "endpoint_pair_free", 32, ["entry_free", "entry_free"])
        inspect_frame(elf, "object_free", 48, ["pool_give", "share_sub"], tail="entry_free")
        inspect_frame(elf, "entry_free", 48, ["share_sub", "share_sub", "memset"])
        inspect_frame(elf, "pool_give", 16, [], tail="memset")
        inspect_frame(elf, "shell_release", 176,
                      ["g_object_release"] * 2 + ["memset"] * 2 + ["pool_give"])
        inspect(elf, "g_object_release")
    elif name == "clone":
        inspect(elf, "c_clone_rights")
        inspect(elf, "g_clone_rights")
    if name == "release":
        inspect_frame(elf, "c_release", 16, ["endpoint_pair_free", "object_free"])
        inspect_frame(elf, "memset", 0, [])
    elif name in ("lookup", "clone_check"):
        leaves = ["g_lookup_index", "g_lookup_match"]
        if name == "lookup":
            inspect_frame(elf, "cap_lookup", 0, [])
            inspect_frame(elf, "shell_lookup", 48, leaves)
        else:
            leaves.append("g_clone_rights")
            inspect_frame(elf, "c_check", 16, [])
            inspect_frame(elf, "shell_check", 48, leaves)
        for leaf in leaves:
            inspect(elf, leaf)
    log = subprocess.check_output(["_build/vzrun", "_build/linux/Image", elf.with_suffix(".cpio"),
                                   "console=hvc0 quiet", "512", "1", "timeout=30"],
                                  text=True, stderr=subprocess.STDOUT, timeout=45)
    print(log)
    assert name + " comparison passed" in log
    if name == "clone":
        assert "Space SNAPSHOT: 0 with bit 63: -6" in log
    groups = re.findall(r"^(\w+ )?Hz (\d+) decisions (\d+)\n((?:ticks C G \d+ \d+\n)+)", log, re.M)
    labels = [""]
    if name == "reserve":
        labels = ["free ", "room ", "grow ", "admit ", "short ", "grown_short ",
                  "snapshot ", "memory ", "drop_snapshot ", "drop_memory "]
    if name == "release":
        labels = ["space ", "pair ", "both ", "held "]
    if name == "discard":
        labels = ["buffered ", "cascade ", "orphan ", "kept ", "retire ", "retain ",
                  "sweep ", "mixed ", "drop_chain ", "drop_mixed ", "clone_chain ", "clone_mixed ",
                  "stream_channel ", "stream_space "]
    if name == "reach":
        labels = ["cycle ", "rooted "]
    if name == "unbind":
        labels = ["single ", "full "]
    assert [g[0] for g in groups] == labels
    for label, hz, count, lines in groups:
        pairs = re.findall(r"ticks C G (\d+) (\d+)", lines)
        assert len(pairs) == 10
        if label.startswith("stream_"):
            assert count == "64"
        for side, times in zip("CG", zip(*pairs)):
            ns = [int(t) * 1e9 / int(hz) / int(count) for t in times]
            print(f"{label}{side} ns/decision: {statistics.median(ns):.3f} ({min(ns):.3f}–{max(ns):.3f})")


def run():
    DIR.mkdir(parents=True, exist_ok=True)
    subprocess.run(["gmake", test.BUILD / "export", test.BUILD / "target.bin", "conform"], check=True)
    rows = Path("_build/clone.trace").read_text().splitlines()
    with (DIR / "clone.inc").open("w") as out:
        for line in rows:
            _, _, kind, held, request, allowed = map(int, line.split())
            print(f"{{ {kind}u, {held}u, {request}ULL, {allowed} }},", file=out)
    test.session(compile_leaves)
    trials = ("clone", "lookup", "clone_check", "reserve", "release", "discard", "reach", "unbind")
    subprocess.run(["gmake", "-f", "Makefile", "-f", "tests/compiler/bedrock.mk",
                    *(DIR / (name + ".cpio") for name in trials)], check=True)
    for name in trials:
        compare(name)


if __name__ == "__main__":
    run()
