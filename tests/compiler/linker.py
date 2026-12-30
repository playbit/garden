"""N7. Exercise the flat linker with the exact successful N5 and N6 inputs."""
from collections import Counter
import hashlib
import json
from pathlib import Path
import struct
import sys
from itertools import product
import subprocess
import tempfile

import catalog
import hello
import models
import runtime
import suite
import test
from desktop.recovery import program_output

BUILD = test.BUILD
DIR = BUILD / "linker"
WEB = Path("_build/web/native")
MAKE = hello.MAKE + ["-f", "tests/compiler/linker.mk"]
BASE = 0x40000000
PROGRAM_MAX = 0x400000


def sections(data):
    offset, = struct.unpack_from("<Q", data, 40)
    n, names = struct.unpack_from("<HH", data, 60)
    strings, = struct.unpack_from("<Q", data, offset + 64 * names + 24)
    for i in range(1, n):
        p = offset + 64 * i
        name, kind, flags, _, pos, size = struct.unpack_from("<IIQQQQ", data, p)
        start = strings + name
        yield data[start:data.index(0, start)].decode(), p, kind, flags, pos, size


def inventory(paths):
    kinds, symbols, rels = Counter(), Counter(), Counter()
    for path in paths:
        data = path.read_bytes()
        for name, _, kind, flags, pos, size in sections(data):
            kinds[name.split(".")[1], kind, flags] += 1
            if kind == 2:
                for i in range(pos, pos + size, 24):
                    symbols[data[i + 4]] += 1
            elif kind == 4:
                for i in range(pos, pos + size, 24):
                    rels[struct.unpack_from("<I", data, i + 8)[0]] += 1
    print("objects", *paths)
    print("sections", dict(kinds), "symbol info", dict(symbols), "relocations", dict(rels))
    assert rels.keys() == {257, 258, 275, 277, 278, 282, 283, 285, 286, 299}


def bundle(files):
    return b"".join(struct.pack("<I", len(d)) + d for d in files)


def link(peer, target, source, objects, page, *, abi=False, stress=0, spaces=b"", assets=b"", program=b"", writer=0,
         capacity=PROGRAM_MAX, error=None):
    header = struct.pack("<IIIIIIB", capacity, len(source), len(page), len(spaces), len(assets), len(program), writer)
    payload = header + source + page + spaces + assets + program + objects
    return test.request(peer, target, payload, mode=stress or (10 if abi else 11), error=error)


def control(files, page, web):
    directory = WEB / "linker" if web else DIR
    make = MAKE + ["TARGET=web"] if web else MAKE
    # Host-only reference. Disable SHF_MERGE and SHF_STRINGS in private
    # copies so the two linkers lay out the same bytes in the same order.
    args = []
    for i, data in enumerate(files):
        copy = bytearray(data)
        for _, p, _, flags, _, _ in sections(data):
            if flags in (18, 50):
                struct.pack_into("<Q", copy, p + 8, 2)
                struct.pack_into("<Q", copy, p + 56, 0)
        path = directory / f"{i}.o"
        path.write_bytes(copy)
        args.append(str(path))
    symbols = {page[p:p + 6].decode(): struct.unpack_from("<Q", page, p + 7)[0] for p in (22, 37, 52)}
    digest = hashlib.sha256(page).digest()
    symbols.update({f"garden_digest{i}": n for i, n in enumerate(struct.unpack("<4Q", digest))})
    args.extend(f"--defsym={name}=0x{value:x}" for name, value in symbols.items())
    (directory / "control.args").write_text("\n".join(args) + "\n")
    subprocess.run(make + ["linker-control"], check=True)
    table = {}
    for line in (directory / "control.nm").read_text().splitlines():
        addr, size, _, name = line.split()
        table[name] = int(addr, 16), int(size, 16)
    return (directory / "control.bin").read_bytes(), table


def verify(image, table, target, page, expected_flags=0):
    entry, flags, blocks, fault, isa, digest, shared = struct.unpack_from("<IIQII32sQ", image)
    assert table["_start"][0] == table["__binary_start"][0] == BASE
    assert entry == 0x14000010 and flags == expected_flags
    assert fault >> 26 == 5 and BASE + 16 + 4 * (fault & 0x3ffffff) == table["cell_handle_fault"][0]
    assert isa == struct.unpack_from("<I", target)[0] and digest == hashlib.sha256(page).digest()
    assert 68 <= shared == table["__binary_shared"][0] <= len(image)
    end = table["__binary_end"][0]
    bss = table["__bss_end"][0]
    assert BASE + len(image) == end <= bss <= 0x7fe00000 - 0x80000 and bss % 16 == 0
    assert 1 <= blocks == table["__ram_blocks"][0] <= 511
    assert blocks == (bss + 0x80000 - BASE + 0x1fffff) // 0x200000


def compare(peer, target, path, objects, page, abi=False, *, web=False):
    source = path.read_bytes()
    # A persistent root or a private record primitive writes the default
    # store. The adjacent mailbox offer intrinsic (140) needs no store.
    writer = any((op == 71 and site == 3) or (op == 37 and 125 <= ident <= 139)
                 for op, site, ident in struct.iter_unpack("<HHH10x", source[8:]))
    spaces = next((i for i in range(8, len(source), 16) if source[i] == 88), 0)
    image = link(peer, target, source, bundle(objects), page, abi=abi, writer=writer and not spaces)
    obj = test.request(peer, target, source, mode=7 if abi else 9)
    control_input = [d or obj for d in objects]
    expected, table = control(control_input, page, web)
    assert image == expected, (path, len(image), len(expected),
                               next((i for i, (a, b) in enumerate(zip(image, expected)) if a != b), None))
    assets = next((i for i in range(8, len(source), 16) if source[i] == 86), 0)
    catalog = next((i for i in range(8, len(source), 16) if source[i] == 87), 0)
    trailer = b""
    if catalog:
        trailer = b"".join(source[j + 8:j + 16] for j in range(catalog + 16, catalog + 304, 16))[:140]
        assert trailer.startswith(b"GRNPRG4\0") and image.endswith(trailer)
    if assets:
        size, = struct.unpack_from("<H", source, assets + 4)
        ids = b"".join(source[j + 8:j + 16] for j in range(assets + 16, assets + 16 + 2 * size, 16))
        assert image.endswith(ids + b"GRNAS02\0" + struct.pack("<II", size // 32, 0) + trailer)
    flags = writer
    if spaces:
        flags = table["cell_binary_flags"][0] & ~2
        size, = struct.unpack_from("<H", source, spaces + 4)
        access = b"".join(source[j + 8:j + 16] for j in range(spaces + 16, spaces + 16 + 2 * size, 16))
        assert flags >= BASE and image[flags - BASE:flags - BASE + size] == access[:size]
    verify(image, table, target, page, flags + (2 if assets else 0))
    return image, table


def run(name, image):
    path = DIR / f"{name}.bin"
    path.write_bytes(image)
    log = subprocess.check_output(["./run.sh", "incognito=1", path], stderr=subprocess.STDOUT,
                                  text=True, timeout=90)
    assert "cc-service:" not in log
    return log


def changed(data, pos, fmt, value):
    out = bytearray(data)
    struct.pack_into("<" + fmt, out, pos, value)
    return bytes(out)


def grow_text(files, extra):
    """Grow a reachable input section without changing its relocations."""
    out = files.copy()
    index = next(i for i, d in enumerate(files) if b".text.app_write\0" in d)
    data = files[index]
    _, header, _, _, pos, n = next(row for row in sections(data) if row[0] == ".text.app_write")
    table, = struct.unpack_from("<Q", data, 40)
    assert extra % 4 == 0 and extra >= 0
    more = data[pos:pos + n] + struct.pack("<I", 0xd503201f) * (extra // 4)
    more += bytes(-len(more) % 8)
    new = bytearray(data[:table] + more + data[table:])
    struct.pack_into("<Q", new, 40, table + len(more))
    struct.pack_into("<QQ", new, header + len(more) + 24, table, n + extra)
    out[index] = bytes(new)
    return bundle(out)


def invalid(peer, target, files, page, source, link=link):
    # Test the checked catalog first. Remove it for the synthetic
    # metadata below, which supplies its own programs and grants.
    pos = next(i for i in range(8, len(source), 16) if source[i] == 87)
    bad = changed(source, pos + 24, "B", 0)
    link(peer, target, bad, bundle(files), page, error="bad metadata")
    bad = changed(source, pos + 300, "I", 1)
    link(peer, target, bad, bundle(files), page, error="bad program padding")
    link(peer, target, source, bundle(files), page, program=b"GRNPRG4\0" + bytes(132), error="program mismatch")
    source = changed(source[:pos] + source[pos + 304:], 4, "I", (len(source) - 8) // 16 - 19)
    objects = bundle(files)
    rejected = 0

    def reject(error, payload=objects, runtime=page, **kwargs):
        nonlocal rejected
        link(peer, target, source, payload, runtime, error=error, **kwargs)
        rejected += 1

    reject("short object", objects[:-1])
    reject("native sections", bundle([*files, b""]))
    reject("bad ELF symbol", bundle([*files, files[-1]]))
    reject("invalid image size", capacity=64)
    reject("bad linker request", capacity=PROGRAM_MAX + 1)
    # Index zero stays empty. Hello contributes one native section.
    # Repeating an empty note changes no live bytes at the exact limit.
    limit = 1536
    used = 1 + sum(1 for f in files if f for _ in sections(f))
    remaining = limit - 1 - used
    assert remaining >= 0
    i = next(i for i, f in reversed(list(enumerate(files))) if b".note.GNU-stack\0" in f)
    data = files[i]
    pos = next(h for name, h, *_ in sections(data) if name == ".note.GNU-stack")
    count, = struct.unpack_from("<H", data, 60)

    def padded(extra):
        copy = changed(data, 60, "H", count + extra) + data[pos:pos + 64] * extra
        return bundle(files[:i] + [copy] + files[i + 1:])

    image = link(peer, target, source, objects, page)
    assert link(peer, target, source, padded(remaining), page) == image
    # Unreferenced globals (for example in sys.garden) must not
    # shift the SDK's .bss addresses or __bss_end. Add four ints.
    unused = b"".join(struct.pack("<4Hq", 71, 1, i, 1, 0) for i in range(1, 5))
    extra = changed(source[:8] + unused + source[8:], 4, "I", (len(source) - 8) // 16 + 4)
    assert link(peer, target, extra, objects, page) == image
    reject("bad ELF or section bounds", padded(remaining + 1))
    reject("bad linker request", writer=2)
    for broken in (page[:67], page[:-1], page + bytes(4096), changed(page, 0, "I", 0),
                   changed(page, 18, "I", 0), changed(page, 29, "Q", BASE),
                   changed(page, 29, "Q", BASE - 0x1ffff), changed(page, 67, "I", 0x94000000),
                   changed(page, 67, "I", 0x14004000), changed(page, 67, "I", 0x14000000),
                   changed(page, 67, "I", 0xd61f0000), changed(page, 67, "I", 0x90000000),
                   changed(page, 67, "I", 0x58000000), changed(page, 67, "I", 0xd4000001),
                   changed(page, 67, "I", 0), changed(page, len(page) - 4, "I", 0x91000400)):
        reject("bad runtime", runtime=broken)

    # The selectable SDK entry has relocations for the header words.
    # Direct the call to cell_ready at the absolute zero flags symbol
    # to force an out-of-range branch without creating a huge image.
    index = next(i for i, data in enumerate(files) if b".text._start\0" in data)
    start = files[index]
    byname = {name: (h, pos) for name, h, _, _, pos, _ in sections(start)}
    text_h, text = byname[".text._start"]
    rel_h, rel = byname[".rela.text._start"]
    _, sym = byname[".symtab"]
    _, names = byname[".strtab"]
    flags = start.index(b"cell_binary_flags\0") - names
    ready = start.index(b"cell_ready\0") - names
    row = next(i for i in range(sym, names, 24) if struct.unpack_from("<I", start, i)[0] == ready)
    for error, pos, fmt, value in [
        ("bad ELF", 0, "B", 0), ("bad ELF", 18, "H", 62), ("bad ELF", 40, "Q", 2**64 - 1),
        ("bad ELF", text_h + 24, "Q", text + 1), ("bad ELF", text_h + 32, "Q", 2**63),
        ("bad ELF", text_h + 48, "Q", 3), ("unsupported", text_h + 8, "Q", 7),
        ("unsupported", rel_h + 44, "I", 65535), ("bad ELF symbol", row + 4, "B", 0x1f),
        ("invalid relocation", row, "I", flags), ("bad ELF relocation", rel, "Q", 5),
        ("bad ELF relocation", rel + 8, "I", 999), ("bad ELF relocation", rel + 12, "I", 0),
        ("bad ELF relocation", rel + 16, "Q", 2**63 - 1), ("bad ELF relocation", rel + 24, "Q", 0),
        ("invalid image header", text, "I", 0x1400000f), ("invalid image header", text + 20, "I", 0),
    ]:
        reject(error, bundle(files[:index] + [changed(start, pos, fmt, value)] + files[index + 1:]))
    # A well-bounded NOBITS section can still run into the boot block.
    index = next(i for i, data in enumerate(files) if b".bss.groups\0" in data)
    stack = files[index]
    header = next(h for n, h, *_ in sections(stack) if n == ".bss.groups")
    huge = changed(stack, header + 32, "Q", 511 * 0x200000 - 0x80000)
    reject("invalid image size", bundle(files[:index] + [huge] + files[index + 1:]))

    assets = bytes(32) + b"x" * 32 + b"GRNAS02\0" + struct.pack("<II", 2, 0)
    program = b"GRNPRG4\0" + bytes(132)
    for bad in (assets[:-1], bytes(64) + assets[64:], assets[32:64] + assets[:32] + assets[64:]):
        reject("bad metadata", assets=bad)
    for bad in (program[:-1], changed(program, 72, "H", 2), changed(program, 74, "H", 2)):
        reject("bad metadata", program=bad)
    # Two rows, three namespace slots including the default, and two
    # NUL-padded names. The table is part of the read-only prefix.
    spaces = struct.pack("<6I65s65s2x", 3, 2, 7, 1, 2, 2, b"notes", b"archive")
    for bad in (spaces[:-1], changed(spaces, 0, "I", 33), changed(spaces, 4, "I", 0xffffffff),
                changed(spaces, 8, "I", 8), changed(spaces, 20, "I", 1), changed(spaces, 24, "B", 0),
                changed(spaces, 89, "65s", b"notes"), changed(spaces, 89, "65s", b"x" * 65),
                changed(spaces, 155, "B", 1)):
        reject("bad metadata", spaces=bad)
    reject("bad metadata", spaces=spaces, writer=1)
    # Every failed request must leave the next frame intact.
    image = link(peer, target, source, objects, page, assets=assets, program=program, writer=1)
    assert image.endswith(assets + program) and struct.unpack_from("<I", image, 4)[0] == 3
    image = link(peer, target, source, objects, page, spaces=spaces, assets=assets, program=program)
    flags, = struct.unpack_from("<I", image, 4)
    shared, = struct.unpack_from("<Q", image, 56)
    assert flags % 4 == 2 and flags - BASE - 2 == shared - len(spaces)
    assert image[shared - len(spaces):shared] == spaces and image.endswith(assets + program)
    # Include alignment, trailer and zero-fill accounting at the
    # program catalog limit. Neither the next size nor one byte
    # less capacity may yield a truncated image.
    def sized(size):
        # Read-only data is aligned to 16 bytes, so more text moves the end
        # in steps of 16. The namespace table after it makes up the rest:
        # one more row is 8 bytes and three more names are 196.
        rest = (size - len(image)) % 16
        names = [b"notes", b"archive", b"a", b"b", b"c"][:5 if rest % 8 else 2]
        rows = 3 if rest >= 8 else 2
        table = struct.pack(f"<{2 + 2 * rows}I", 1 + len(names), rows, 7, 1, *[2, 2] * (rows - 1))
        table += b"".join(name.ljust(65, b"\0") for name in names)
        table += bytes(-len(table) % 4)
        return grow_text(files, size - len(image) - len(table) + len(spaces)), table

    exact, table = sized(PROGRAM_MAX)
    metadata = dict(spaces=table, assets=assets, program=program)
    large = link(peer, target, source, exact, page, **metadata)
    assert len(large) == PROGRAM_MAX and large.endswith(assets + program)
    assert struct.unpack_from("<Q", large, 8)[0] >= 3
    reject("invalid image size", exact, capacity=len(large) - 1, **metadata)
    larger, table = sized(PROGRAM_MAX + 4)
    reject("invalid image size", larger, spaces=table, assets=assets, program=program)
    print(rejected, "malformed inputs rejected and namespace rows, ordered assets and interface preserved")


def selected_hello(programs):
    # Both instruction sets run on the Mac. This tests web profile
    # selection in Garden separately from execution in a browser.
    with tempfile.TemporaryDirectory(dir=runtime.NATIVE) as tmp:
        with runtime.instance(Path(tmp)) as (_, console, garden, _, push):
            for name, page, image in programs:
                push(page)
                start = console.stat().st_size
                result = garden("start", "-w", "60", push(image), name)
                assert "exited with 0" in result, result
                output = program_output(console, start, name)
                trace = console.read_text(errors="replace")
                assert hello.HELLO.search(output), output
                assert "cc-service:" not in trace
                print(name, "selected runtime", image[24:56].hex(), flush=True)


def pressure(peer, target, files, page):
    data = (BUILD / "app.in").read_bytes()
    image = link(peer, target, data, bundle(files), page, stress=12)
    obj = link(peer, target, data, b"", page, stress=13)
    expected, table = control([d or obj for d in files], page, False)
    assert image == expected and len(image) > 2 << 20
    assert len([name for name in table if name.startswith("g") and name[1:].isdigit()]) >= 7000
    verify(image, table, target, page)
    log = run("pressure", image)
    assert "\nhello\n" in log and "bedrock: cell 0: exit 0:" in log and ": fault:" not in log
    print("large object", len(obj), "bytes, flat", len(image), "bytes")


def prepared(peer, target, files, page, web, web_files, web_page):
    # The same Bedrock launcher grants six Programs and two endpoints.
    # Each pairing gets a fresh store and its own approved binaries.
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "start"))
    import programs
    sys.path.pop(0)

    with tempfile.TemporaryDirectory() as scratch:
        directory = Path(scratch)
        tree = programs.prepare(directory)
        images = {}
        for name in ("typed", "editor", "quiet", "data", "model"):
            path = directory / (name + ".in")
            entry = name + ".main"
            subprocess.run([BUILD / "export", "--program", tree, entry, path], check=True)
            if name == "typed":
                # Dynamic openers must not introduce static requirements.
                rows = subprocess.check_output(["_build/lang", "check", tree, entry, "/dev/stdout"])
                assert len(rows.splitlines()) == 1
                data = path.read_bytes()
                # Reject a digest operation applied to a borrowed handle.
                bad = bytearray(data)
                i = next(i for i in range(8, len(data), 16) if data[i] == 104)
                bad[i] = 98
                test.request(peer, target, bad, mode=9, error="bad checked operation")
                # The eighth field is a writer, never a Program.
                bad = bytearray(data)
                i = next(i for i in range(8, len(data), 16) if data[i] == 97)
                bad[i + 11] |= 1 << 7
                test.request(peer, target, bad, mode=9, error="bad checked operation")
            native, _ = compare(peer, target, path, files, page)
            browser, _ = compare(peer, web, path, web_files, web_page, web=True)
            control = (directory / (name + ".bin")).read_bytes()
            assert control[-140:] == native[-140:] == browser[-140:], name
            images[name] = {"C": control, "native": native}

        for caller, workers in product(("C", "native"), repeat=2):
            print("typed starts", caller, "to", workers, flush=True)
            for name, versions in images.items():
                (directory / (name + ".bin")).write_bytes(versions[caller if name == "typed" else workers])
            programs.run(directory, directory / f"{caller}-{workers}.img")


def check(peer):
    target = (BUILD / "target.bin").read_bytes()
    page = (DIR / "runtime.bin").read_bytes()
    paths = [Path(p) for p in (DIR / "objects").read_text().splitlines()]
    helpers = [BUILD / "app" / f"test-{n}.o" for n in ("app", "abi", "calls")]
    support = [Path(p) for p in (DIR / "support").read_text().splitlines()]
    inventory(paths + helpers + support)
    sdk = [p.read_bytes() for p in paths] + [b""]
    abi = sdk + [p.read_bytes() for p in helpers]
    main, _ = compare(peer, target, BUILD / "app.in", abi, page, True)
    log = run("main", main)
    assert "\nhello\n" in log and "bedrock: cell 0: exit 0:" in log and ": fault:" not in log
    pressure(peer, target, abi, page)
    abi[paths.index(DIR / "start.o")] = (DIR / "checked.o").read_bytes()
    checked, _ = compare(peer, target, BUILD / "app.in", abi, page, True)
    log = run("checked", checked)
    assert "\nnative calls passed\n" in log and "bedrock: cell 0: exit 0:" in log and log.count(": fault:") == 4

    files = sdk + [p.read_bytes() for p in support]
    invalid(peer, target, files, page, (BUILD / "hello.in").read_bytes())
    image, _ = compare(peer, target, BUILD / "hello.in", files, page)
    assert image == link(peer, target, (BUILD / "hello.in").read_bytes(), bundle(files), page)
    log = run("hello", image)
    assert hello.HELLO.search(log) and "bedrock: cell 0: exit 0:" in log and ": fault:" not in log
    print("G Hello", len(image), "bytes", hashlib.sha256(image).hexdigest())
    web = (WEB / "target.bin").read_bytes()
    paths = (WEB / "linker" / "objects").read_text().splitlines()
    extra = (WEB / "linker" / "support").read_text().splitlines()
    web_files = [Path(p).read_bytes() for p in paths] + [b""] + [Path(p).read_bytes() for p in extra]
    web_page = (WEB / "linker" / "runtime.bin").read_bytes()
    assert web[:4] != target[:4] and web_page != page
    programs = []
    for profile, descriptor, objects in (("native", target, files), ("web", web, web_files)):
        for revision in ("stock", "edited"):
            selected = (BUILD / revision / (profile + ".bin")).read_bytes()
            other, _ = compare(peer, descriptor, BUILD / "hello.in", objects, selected,
                               web=profile == "web")
            assert other[24:56] != image[24:56]
            programs.append((profile + revision, selected, other))
    assert len({program[2][24:56] for program in programs}) == len(programs)
    selected_hello(programs)
    prepared(peer, target, files, page, web, web_files, web_page)

    rows = json.loads((suite.OUT / "results.json").read_text())
    counts = Counter(r["status"] for r in rows.values())
    assert not counts["failed"] and not counts["unsupported"] and counts["linked"] and counts["ran"]
    for name, row in rows.items():
        if row["status"] not in ("linked", "ran"):
            continue
        path = suite.OUT / (name + ".in")
        image, table = compare(peer, target, path, files, page)
        other, _ = compare(peer, web, path, web_files, web_page, web=True)
        assert image[20:56] != other[20:56]
        if name.startswith("model.") or name.removeprefix("src.") in models.MAINS:
            binary = DIR / f"{name}.bin"
            binary.write_bytes(image)
            assert models.run(name, binary, suite.OUT) == row["control"]
        elif name in suite.MIGRATIONS or name in catalog.CASES:
            (DIR / f"{name}.bin").write_bytes(image)
        elif row["status"] == "ran" and suite.restart(row["expected"]):
            binary = DIR / f"{name}.bin"
            binary.write_bytes(image)
            suite.boots([binary, binary], row["expected"])
        elif row["status"] == "ran":
            addr, size = table["cell_main"]
            suite.output(run(name, image), row["expected"], (addr, addr + size))
    catalog.run(DIR)
    suite.upgrade({name: [DIR / (name + ".bin")] for name in suite.MIGRATIONS})
    print("N6 flat links per profile", counts["linked"] + counts["ran"], "ran on Mac", counts["ran"],
          "outside the accepted subset", counts["unsupported"])


if __name__ == "__main__":
    subprocess.run(MAKE + ["linker-input"], check=True)
    subprocess.run(MAKE + ["TARGET=web", "linker-input"], check=True)
    catalog.prepare()
    test.session(check, batch=True)
