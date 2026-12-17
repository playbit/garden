"""N7. Exercise the flat linker with the exact successful N5 and N6 inputs."""
from collections import Counter
import hashlib
import json
from pathlib import Path
import struct
import subprocess

import hello
import suite
import test

BUILD = test.BUILD
DIR = BUILD / "linker"
MAKE = hello.MAKE + ["-f", "tests/compiler/linker.mk"]
BASE = 0x40000000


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


def link(peer, target, source, objects, page, *, abi=False, assets=b"", program=b"", writer=0,
         capacity=0x200000, error=None):
    header = struct.pack("<IIIIIB", capacity, len(source), len(page), len(assets), len(program), writer)
    payload = header + source + page + assets + program + objects
    return test.request(peer, target, payload, mode=10 if abi else 11, error=error)


def control(files, page):
    # Host-only reference. Disable SHF_MERGE and SHF_STRINGS in private
    # copies so the two linkers lay out the same bytes in the same order.
    args = []
    for i, data in enumerate(files):
        copy = bytearray(data)
        for _, p, _, flags, _, _ in sections(data):
            if flags in (18, 50):
                struct.pack_into("<Q", copy, p + 8, 2)
                struct.pack_into("<Q", copy, p + 56, 0)
        path = DIR / f"{i}.o"
        path.write_bytes(copy)
        args.append(str(path))
    symbols = {page[p:p + 6].decode(): struct.unpack_from("<Q", page, p + 7)[0] for p in (22, 37, 52)}
    digest = hashlib.sha256(page).digest()
    symbols.update({f"garden_digest{i}": n for i, n in enumerate(struct.unpack("<4Q", digest))})
    args.extend(f"--defsym={name}=0x{value:x}" for name, value in symbols.items())
    (DIR / "control.args").write_text("\n".join(args) + "\n")
    subprocess.run(MAKE + ["linker-control"], check=True)
    table = {}
    for line in (DIR / "control.nm").read_text().splitlines():
        addr, size, _, name = line.split()
        table[name] = int(addr, 16), int(size, 16)
    return (DIR / "control.bin").read_bytes(), table


def verify(image, table, target, page):
    entry, flags, blocks, fault, isa, digest, shared = struct.unpack_from("<IIQII32sQ", image)
    assert table["_start"][0] == table["__binary_start"][0] == BASE
    assert entry == 0x14000010 and not flags
    assert fault >> 26 == 5 and BASE + 16 + 4 * (fault & 0x3ffffff) == table["cell_handle_fault"][0]
    assert isa == struct.unpack_from("<I", target)[0] and digest == hashlib.sha256(page).digest()
    assert 68 <= shared == table["__binary_shared"][0] <= len(image)
    end = table["__binary_end"][0]
    bss = table["__bss_end"][0]
    assert BASE + len(image) == end <= bss <= 0x7fe00000 - 0x80000 and bss % 16 == 0
    assert 1 <= blocks == table["__ram_blocks"][0] <= 511
    assert blocks == (bss + 0x80000 - BASE + 0x1fffff) // 0x200000


def compare(peer, target, path, objects, page, abi=False):
    source = path.read_bytes()
    image = link(peer, target, source, bundle(objects), page, abi=abi)
    obj = test.request(peer, target, source, mode=7 if abi else 9)
    control_input = [d or obj for d in objects]
    expected, table = control(control_input, page)
    assert image == expected, (path, len(image), len(expected),
                               next((i for i, (a, b) in enumerate(zip(image, expected)) if a != b), None))
    verify(image, table, target, page)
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


def invalid(peer, target, files, page):
    source = (BUILD / "hello.in").read_bytes()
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
    reject("bad linker request", capacity=0x200001)
    reject("bad linker request", writer=2)
    for broken in (page[:67], page[:-1], page + bytes(4096), changed(page, 0, "I", 0),
                   changed(page, 18, "I", 0), changed(page, 29, "Q", BASE),
                   changed(page, 29, "Q", BASE - 0x1ffff), changed(page, 67, "I", 0x94000000),
                   changed(page, 67, "I", 0x14004000)):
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
    # Every failed request must leave the next frame intact.
    image = link(peer, target, source, objects, page, assets=assets, program=program, writer=1)
    assert image.endswith(assets + program) and struct.unpack_from("<I", image, 4)[0] == 3
    print(rejected, "malformed inputs rejected and ordered assets + interface preserved")


def check(peer):
    target = (BUILD / "target.bin").read_bytes()
    page = (DIR / "runtime.bin").read_bytes()
    paths = [Path(p) for p in (DIR / "objects").read_text().splitlines()]
    helpers = [BUILD / "app" / f"test-{n}.o" for n in ("app", "abi", "calls")]
    inventory(paths + helpers + [BUILD / "support.o"])
    sdk = [p.read_bytes() for p in paths] + [b""]
    abi = sdk + [p.read_bytes() for p in helpers]
    main, _ = compare(peer, target, BUILD / "app.in", abi, page, True)
    log = run("main", main)
    assert "\nhello\n" in log and "bedrock: cell 0: exit 0:" in log and ": fault:" not in log
    abi[paths.index(DIR / "start.o")] = (DIR / "checked.o").read_bytes()
    checked, _ = compare(peer, target, BUILD / "app.in", abi, page, True)
    log = run("checked", checked)
    assert "\nnative calls passed\n" in log and "bedrock: cell 0: exit 0:" in log and log.count(": fault:") == 4

    files = sdk + [(BUILD / "support.o").read_bytes()]
    invalid(peer, target, files, page)
    image, _ = compare(peer, target, BUILD / "hello.in", files, page)
    assert image == link(peer, target, (BUILD / "hello.in").read_bytes(), bundle(files), page)
    log = run("hello", image)
    assert hello.HELLO.search(log) and "bedrock: cell 0: exit 0:" in log and ": fault:" not in log
    print("G Hello", len(image), "bytes", hashlib.sha256(image).hexdigest())
    for revision in ("stock", "edited"):
        selected = (BUILD / revision / "native.bin").read_bytes()
        other, _ = compare(peer, target, BUILD / "hello.in", files, selected)
        assert other[24:56] != image[24:56]
        print("selected", revision, other[24:56].hex())

    rows = json.loads((suite.OUT / "results.json").read_text())
    counts = Counter(r["status"] for r in rows.values())
    assert not counts["failed"] and counts["linked"] and counts["ran"]
    for name, row in rows.items():
        if row["status"] not in ("linked", "ran"):
            continue
        path = suite.OUT / (name + ".in")
        image, table = compare(peer, target, path, files, page)
        if row["status"] == "ran":
            addr, size = table["cell_main"]
            suite.output(run(name, image), row["expected"], (addr, addr + size))
    print("N6 flat links", counts["linked"] + counts["ran"], "ran", counts["ran"],
          "outside the accepted subset", counts["unsupported"])


if __name__ == "__main__":
    subprocess.run(MAKE + ["linker-input"], check=True)
    test.session(check)
