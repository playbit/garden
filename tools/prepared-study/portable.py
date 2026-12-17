"""Local accounting for #411. No provider, authority or transfer protocol."""
from dataclasses import replace
from pathlib import Path
import struct
import sys

from compare import digest, open_result, prepare, public_id, read, refused

RANGE = 1 << 63
CHUNK = 2 << 20


def check_asset(key, length, data):
    # Match cell/system_assets.h for the two kinds in the measured catalog.
    if length & RANGE:
        assert len(data) == 64 and digest(data) == key
        magic, size, created, changed, _ = struct.unpack("<8sQqq32s", data)
        assert magic == b"GRDNBLB2" and created == changed == 0
        assert 0 < size <= 65536 * CHUNK and length == (RANGE | size)
    else:
        assert len(data) == length and public_id(digest(data), length) == key


def assets_from(data):
    magic, n = struct.unpack_from("<8sQ", data)
    assert magic == b"GRNSYS3\0" and n <= 60
    entries = {}
    offset = 16 + 40 * n
    for i in range(n):
        length, key = struct.unpack_from("<Q32s", data, 16 + i * 40)
        end = offset + (64 if length & RANGE else length)
        assert key not in entries and end <= len(data)
        entries[key] = length, data[offset:end]
        check_asset(key, *entries[key])
        offset = end
    assert offset == len(data)
    return entries


def rebuild(keys, available):
    table = bytearray(struct.pack("<8sQ", b"GRNSYS3", len(keys)))
    bodies = []
    for key in keys:
        length, body = available[key]
        check_asset(key, length, body)
        table.extend(struct.pack("<Q32s", length, key))
        bodies.append(body)
    return bytes(table) + b''.join(bodies)


def check_file(data, key, length):
    # A locator or a claimed size never substitutes for hashing the payload.
    assert len(data) == length and digest(data) == key


def locate(keys, lengths):
    assert len(lengths) == 8 * len(keys)
    return [public_id(key, n) for key, (n,) in zip(keys, struct.iter_unpack("<Q", lengths))]


def inventory(body, content, have):
    # Only the executable and native digests need length hints for public
    # v1 lookup. Work in selection order so indexes need no second key list.
    n, leaves, catalog = body[4:7]
    order = [body[7+i*32:39+i*32] for i in range(n + leaves + catalog)]
    assert set(order) == content.keys()
    missing = [key for key in order if key not in have]
    lengths = b''.join(struct.pack("<Q", content[key]) for key in missing)
    locators = locate(missing, lengths)
    if missing:
        refused(lambda: locate(missing, lengths[:-1]))
        wrong = bytes([lengths[0] ^ 1]) + lengths[1:]
        assert locate(missing, wrong) != locators
    assert all(locator != key for locator, key in zip(locators, missing))
    return len(lengths), sum(content[key] for key in missing)


def check(directory, labels, build, available):
    installed = (build / "apps/init.bin").read_bytes()[24:56]
    source = (build / "apps/source.bin").read_bytes()
    previous = set()
    for label in labels:
        rows, payload, catalog = read(directory / (label + ".stage"), installed)
        entry = next(iter(rows))
        headers = {x.b: x.p for x in rows.values()}
        native, = payload.keys() - headers.keys() - {catalog}
        check_file(source, native, payload[native])
        assert source[24:56] == installed
        if label == "one":
            # The checkout may legitimately have built a different B for P.
            image = (build / "programs/sys/garden.g.bin").read_bytes()
            if digest(image) == rows[entry].b:
                check_file(image, rows[entry].b, rows[entry].size)
                assert image[24:56] == installed and image[-140:-132] == b"GRNPRG4\0"
                assert image[-132:-100] == entry
                print("checked desktop entry trailer and runtime")
        refused(lambda: check_file(source, native, len(source) + 1))
        refused(lambda: check_file(source[:-1] + bytes([source[-1] ^ 1]), native, len(source)))

        packed, objects = prepare("indexed", entry, rows, catalog)
        assert objects[packed] == (directory / "objects-indexed" / packed.hex()).read_bytes()
        # The same verified executables can be associated with a different
        # recipe or T. Reverse enumeration too. Neither belongs in the choice.
        other = {p: replace(x, tool=digest(x.tool), edges=x.edges[::-1])
                 for p, x in reversed(list(rows.items()))}
        assert prepare("indexed", entry, other, catalog) == (packed, objects)
        keys = sorted({key for row in rows.values() for key in row.assets})
        rebuilt = rebuild(keys, available)
        check_file(rebuilt, catalog, payload[catalog])
        refused(lambda: rebuild(keys, {k: v for k, v in available.items() if k != keys[0]}))
        for key in keys:
            length, body = available[key]
            refused(lambda: check_asset(key, length, bytes([body[0] ^ 1]) + body[1:]))

        # Omit the catalog reference. Derive its contents solely from the
        # verified image manifests after resolving the selected B values.
        direct, pool = prepare("assets", entry, rows, catalog)
        content = {k: v for k, v in payload.items() if k != catalog}
        p, bindings, leaves, edges, _ = open_result(direct, pool, headers, content)
        assert p == entry and leaves == {native} and bindings == {p: x.b for p, x in rows.items()}
        assert {p: sorted(x.edges) for p, x in rows.items()} == {p: sorted(e) for p, e in edges.items()}
        assert sorted({k for p in bindings for k in rows[p].assets}) == keys
        assert prepare("assets", entry, other, catalog) == (direct, pool)
        assert len(pool[direct]) == len(objects[packed]) - 32
        # Corrupt the entry's first edge to point to itself, then rehash.
        bad = bytearray(pool[direct])
        bad[8 + 32 * len(content)] = 0
        corrupt = digest(bad)
        refused(lambda: open_result(corrupt, {corrupt: bytes(bad)}, headers, content))

        ranges = [available[k][0] ^ RANGE for k in keys if available[k][0] & RANGE]
        chunks = sum((size + CHUNK - 1) // CHUNK for size in ranges)
        print(label, "packed / by ID", len(objects[packed]), len(pool[direct]),
              "assets", len(keys), "range bodies", sum(ranges), "manifest", chunks * 32)
        for name, body, sizes in [("packed", objects[packed], payload), ("by ID", pool[direct], content)]:
            assert inventory(body, sizes, set(sizes)) == (0, 0)
            hints, missing = inventory(body, sizes, previous)
            if name == "by ID":
                missing += sum(len(available[k][1]) for k in keys if k not in previous)
            print(name, "missing", missing, "hints", hints, "with selection", len(body) + hints + missing)
        previous = set(payload) | set(keys)


if __name__ == "__main__":
    temp = Path(sys.argv[1])
    build = temp / "garden/_build"
    available = assets_from((build / "system-assets").read_bytes())
    check(temp / "small", ("Bfirst", "Bsecond"), build, available)
    check(temp / "desktop", ("one", "two"), build, available)
    print("PASS")
