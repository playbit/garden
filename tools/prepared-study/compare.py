"""Throwaway codecs over checked guest observations. No Garden disk writer."""
from dataclasses import dataclass, replace
from hashlib import sha256
import hmac
from pathlib import Path
import re
from statistics import median
import struct
import sys
from time import perf_counter_ns

if not __debug__:
    raise SystemExit("Run with assertions enabled")


def digest(data):
    return sha256(data).digest()


def public_id(key, n):
    # Public v1 descriptor only. Private storage supplies its own locator.
    return digest(struct.pack("<8sQqq32s", b"GRDNBLB1", n, 0, 0, key))


def ids(data):
    assert len(data) % 32 == 0
    return [data[i:i+32] for i in range(0, len(data), 32)]


@dataclass(frozen=True)
class Image:
    p: bytes
    b: bytes
    size: int
    runtime: bytes
    tool: bytes
    edges: tuple
    assets: tuple


def read(path, installed):
    rows, payload = {}, {}
    source, size = (path.parent / "native").read_text().split()
    native = bytes.fromhex(source)
    payload[native] = int(size)
    catalog = b""
    lines = [l.split()[1:] for l in path.read_text().splitlines() if l.startswith("prepared ")]
    while lines:
        kind, *fields = lines.pop(0)
        if kind == "catalog":
            assert not lines
            catalog = bytes.fromhex(fields[0])
            payload[catalog] = int(fields[1])
            break
        assert kind == "row"
        p, b, n, runtime, tool, ec, ac = fields
        p, b, runtime, tool = map(bytes.fromhex, (p, b, runtime, tool))
        assert p not in rows and b not in payload and runtime == installed
        assets, edges = [], []
        for i in range(int(ac)):
            label, key = lines.pop(0)
            assert label == "asset"
            assets.append(bytes.fromhex(key))
        for i in range(int(ec)):
            label, k, key = lines.pop(0)
            assert label == "edge" and k in ("1", "2")
            edges.append((int(k), bytes.fromhex(key)))
        rows[p] = Image(p, b, int(n), runtime, tool, tuple(edges), tuple(assets))
        payload[b] = int(n)
    assert bool(catalog) == any(x.assets for x in rows.values())
    assert {d for x in rows.values() for k, d in x.edges if k == 2} == {native}
    return rows, payload, catalog


def closure(entry, rows):
    active, seen = set(), set()

    def visit(p):
        assert p not in active
        if p in seen:
            return
        active.add(p)
        row = rows[p]
        assert row.p == p and len(set(row.edges)) == len(row.edges)
        for kind, key in row.edges:
            if kind == 1:
                visit(key)
            else:
                assert kind == 2 and key not in rows
        active.remove(p)
        seen.add(p)

    visit(entry)
    return seen


def prepare(mode, entry, rows, catalog):
    assert 0 < len(rows) <= 16 and closure(entry, rows) == set(rows)
    assert bool(catalog) == any(x.assets for x in rows.values())
    assert len(catalog) in (0, 32)
    for x in rows.values():
        assert all(len(d) == 32 for d in (x.p, x.b, x.tool, x.runtime))
        assert all(len(d) == 32 for _, d in x.edges)
    assert len({x.b for x in rows.values()}) == len(rows)
    pool = {}

    def save(data):
        key = digest(data)
        pool[key] = data
        return key

    order = [entry] + sorted(set(rows) - {entry})
    leaves = sorted({key for x in rows.values() for k, key in x.edges if k == 2})
    assert not set(leaves).intersection(rows)
    assert len(order) + len(leaves) + bool(catalog) <= 16
    if mode == "rows":
        refs = []
        for p in order:
            x = rows[p]
            # Same field widths as init_build.h. Synthetic local tags are
            # only for space accounting. The public reference excludes them.
            key = b'i' + p + x.tool
            value = struct.pack('<III', 2, x.size, len(x.edges)) + x.b + bytes(32)
            value += b''.join(bytes([k]) + d for k, d in x.edges)
            tag = hmac.digest(b"measurement only", key + value, "sha256")
            ref = digest(b'row' + key + value)
            pool[ref] = key + tag + value
            refs.append(ref)
        root = save(b'ROW1' + bytes([len(order), bool(catalog)]) + b''.join(refs) + catalog)
    elif mode == "links":
        done = {}

        def link(p):
            if p not in done:
                x = rows[p]
                children = sorted(link(d) for k, d in x.edges if k == 1)
                direct = sorted(d for k, d in x.edges if k == 2)
                done[p] = save(b'LNK1' + bytes([len(children), len(direct), bool(catalog and p == entry)])
                               + x.b + b''.join(children + direct) + (catalog if p == entry else b''))
            return done[p]
        root = link(entry)
    else:
        # For an eager loader sorting by B works without a preexisting P index.
        if mode != "flat":
            order[1:] = sorted(order[1:], key=lambda p: rows[p].b)
        body = b''.join((p if mode == "flat" else b"") + rows[p].b for p in order)
        if mode == "assets":
            # The image manifests, covered by B, already bind the asset IDs.
            catalog = b""
        body += b''.join(leaves) + catalog
        if mode in ("indexed", "assets"):
            for p in order:
                targets = sorted((order + leaves).index(d) for _, d in rows[p].edges)
                body += bytes([len(targets)] + targets)
        tag = {"flat": b'MAP1', "eager": b'BIN1', "indexed": b'IDX1', "assets": b'AST1'}[mode]
        root = save(tag + bytes([len(order), len(leaves), bool(catalog)]) + body)
    return root, pool


def open_result(root, pool, headers, content):
    # Caller already approved this digest. No compiler, cache or secret argument.
    bindings, edges, leaves, visited = {}, {}, set(), set()

    def get(ref):
        body = pool[ref]
        assert digest(body) == ref
        visited.add(ref)
        return body

    def bind(b, p=None):
        code = headers[b]
        assert b in content and (p is None or code == p) and code not in bindings
        bindings[code] = b
        return code

    data = get(root)
    kind = data[:4]
    if kind == b'ROW1':
        n, c = data[4:6]
        slots = ids(data[6:])
        assert len(slots) == n + c
        for ref in slots[:n]:
            row = pool[ref]
            visited.add(ref)
            assert digest(b'row' + row[:65] + row[97:]) == ref
            version, size, count = struct.unpack_from('<III', row, 97)
            p = bind(row[109:141], row[1:33])
            assert version == 2 and size == content[bindings[p]] and len(row) == 173 + 33 * count
            edges[p] = [(row[i], row[i+1:i+33]) for i in range(173, len(row), 33)]
            leaves.update(d for k, d in edges[p] if k == 2)
        leaves.update(slots[n:])
    elif kind == b'LNK1':
        done = {}

        def visit(ref):
            if ref in done:
                return done[ref]
            node = get(ref)
            n, l, c = node[4:7]
            slots = ids(node[7:])
            assert node[:4] == kind and len(slots) == 1 + n + l + c
            p = bind(slots[0])
            done[ref] = p
            leaves.update(slots[n+1:])
            edges[p] = [(1, visit(x)) for x in slots[1:n+1]] + [(2, x) for x in slots[n+1:n+l+1]]
            return p
        visit(root)
    else:
        assert kind in (b'MAP1', b'BIN1', b'IDX1', b'AST1')
        n, l, c = data[4:7]
        end = 7 + 32 * (n * (2 if kind == b'MAP1' else 1) + l + c)
        slots = ids(data[7:end])
        for i in range(n):
            if kind == b'MAP1':
                bind(slots[i*2+1], slots[i*2])
            else:
                bind(slots[i])
        leaves.update(slots[len(slots)-l-c:])
        if kind in (b'IDX1', b'AST1'):
            assert n and c <= 1 and n + l + c <= 16 and (kind != b'AST1' or not c)
            assert slots[1:n] == sorted(slots[1:n]) and slots[n:n+l] == sorted(set(slots[n:n+l]))
            assert len(set(slots)) == len(slots)
            names = list(bindings) + slots[n:n+l]
            for p in bindings:
                count = data[end]
                end += 1
                targets = data[end:end+count]
                assert list(targets) == sorted(set(targets))
                edges[p] = [(1 if j < n else 2, names[j]) for j in targets]
                end += count
            # Refuse unreachable or circular starts even if the caller supplied
            # the digest of a structurally invalid object.
            pending, reached = set(), set()

            def walk(p):
                assert p not in pending
                if p not in reached:
                    pending.add(p)
                    for k, key in edges[p]:
                        if k == 1:
                            walk(key)
                        else:
                            reached.add(key)
                    pending.remove(p)
                    reached.add(p)

            walk(names[0])
            assert reached == set(names)
        assert end == len(data)
    assert leaves <= content.keys() and not leaves.intersection(bindings)
    return next(iter(bindings)), bindings, leaves, edges, visited


def refused(call):
    try:
        call()
    except (KeyError, AssertionError, IndexError):
        return
    raise AssertionError("unexpected acceptance")


def micros(call):
    samples = []
    for _ in range(31):
        start = perf_counter_ns()
        for i in range(100):
            call()
        samples.append((perf_counter_ns() - start) / 100000)
    return round(median(samples), 2)


def guest_counts(directory):
    print("Ready including restart, calls / read / written")
    for path in sorted(directory.glob("*-cold-*.log")):
        text = path.read_text().split("study ready ", 1)
        assert len(text) == 2
        before = re.findall(r"study end (\d+) (\d+) (\d+)", text[0])
        ready = text[1].split()[:3]
        total = [sum(map(int, group)) for group in zip(*before, ready)]
        print(path.stem, *total)
    for path in sorted(directory.glob("*.stage")):
        print(path.stem, "compiler jobs", path.read_text().count("cc-service: build "))


def measure(directory, labels, installed):
    guest_counts(directory)
    a, b = [read(directory / (name + ".stage"), installed) for name in labels]
    old, first, cat = a
    new, second, _ = b
    entry, other = next(iter(old)), next(iter(new))
    assert entry != other
    headers = {x.b: x.p for x in (*old.values(), *new.values())}
    assets = {x.b: x.assets for x in old.values()}
    missing = second.keys() - first.keys()
    # Inventories contain the first result's exact payloads. Public Blob IDs
    # can be derived from B and size without fetching the bytes.
    have = {public_id(k, n) for k, n in first.items()}
    assert missing == {k for k, n in second.items() if public_id(k, n) not in have}
    delta = sum(second[k] for k in missing)
    # Keep the branch which can start a delayed worker. On the desktop keep
    # the changed leaf (the relay), then separately price keeping Home.
    survivor, = [p for p, x in old.items() if p != entry and
                 (x.edges if directory.name == "small" else x.b not in second)]
    changed = [x for x in old.values() if x.b not in second]
    print(directory.name, "G", len(old), "changed", len(changed), "typed edges",
          sum(len(x.edges) for x in old.values()), "catalog", first[cat], "assets",
          sum(len(x.assets) for x in old.values()))
    print("payload", sum(first.values()), sum(second.values()), "common",
          sum(second.values()) - delta, "new", delta, "retire", sum(x.size for x in changed))
    print("new executables", [(p.hex()[:8], x.size) for p, x in new.items() if x.b in missing])
    # Price only direct requirements. Count a G image once across selections,
    # and a selection once across installations. No trailer or slot framing.
    for location, width in (("image", 33), ("selection", 1)):
        def requirements(x):
            return 1 + width * len(x.edges)
        cold = sum(map(requirements, old.values()))
        switch = sum(requirements(x) for x in new.values()
                     if location == "selection" or x.b in missing)
        print(location, "direct bytes", cold, "switch", switch, "both", cold + switch)
    substitute = survivor
    alternate = digest(b"model alternate" + old[survivor].b)
    if directory.name == "desktop":
        # Compare only. This local artifact never gets a service grant.
        data = (directory.parent / "garden/_build/apps/vault.g.bin").read_bytes()
        assert data[-140:-132] == b"GRNPRG4\0" and data[24:56] == installed
        p = data[-132:-100]
        if p in old and digest(data) != old[p].b:
            substitute, alternate = p, digest(data)
            print("same P", p.hex(), "guest", old[p].b.hex(), "local", alternate.hex())
    for mode in ("rows", "flat", "links", "eager", "indexed"):
        def encode(snapshot):
            rows, _, catalog = snapshot
            return prepare(mode, next(iter(rows)), rows, catalog)

        left, lpool = encode(a)
        right, rpool = encode(b)
        assert left != right
        if directory.name == "small":
            assert encode(read(directory / "Cfirst.stage", installed)) == (left, lpool)
            assert encode(read(directory / "Csecond.stage", installed)) == (right, rpool)
        # Store by immutable digest. Simulate a second legal choice for
        # the same P. A cache update must never substitute it in either boot.
        root = directory / ("objects-" + mode)
        root.mkdir(exist_ok=True)
        versions = lpool | rpool
        for key, data in versions.items():
            (root / key.hex()).write_bytes(data)
        cache = old.copy()
        cache[substitute] = replace(old[substitute], b=alternate)
        alt, other_pool = prepare(mode, entry, cache, cat)
        assert alt != left
        both = versions | other_pool
        candidates = headers | {alternate: substitute}
        available = first | {alternate: old[substitute].size}
        assert open_result(alt, both, candidates, available)[1][substitute] == alternate
        assert open_result(left, both, candidates, available)[1][substitute] == old[substitute].b
        cache.clear()
        frozen = {k: (root / k.hex()).read_bytes() for k in versions}

        def launch():
            return open_result(left, frozen, headers, first)

        for key, expected, payload in [(left, old, first), (right, new, second), (left, old, first)]:
            p, bindings, leaves, edges, used = open_result(key, frozen, headers, payload)
            assert p == next(iter(expected)) and bindings == {p: x.b for p, x in expected.items()}
            assert set(bindings.values()) | leaves == payload.keys()
            assert used == (lpool if key == left else rpool).keys()
            if edges:
                assert {p: sorted(v) for p, v in edges.items()} == {p: sorted(x.edges) for p, x in expected.items()}
        # After rollback and dropping the new result, mark only objects reached
        # by the old one. Check the old survives and the other cannot launch.
        _, _, _, edges, used = launch()
        kept = {k: frozen[k] for k in used}
        assert open_result(left, kept, headers, first) == launch()
        refused(lambda: open_result(right, kept, headers, second))
        refused(lambda: open_result(left, frozen | {left: frozen[right]}, headers, first))
        for k in first:
            refused(lambda: open_result(left, frozen, headers, {d: n for d, n in first.items() if d != k}))
        refused(lambda: open_result(left, frozen, headers | {old[survivor].b: entry}, first))
        refused(lambda: prepare(mode, entry, old, b""))
        refused(lambda: prepare(mode, entry, {p: x for p, x in old.items() if p != survivor}, cat))
        refused(lambda: prepare(mode, entry, old | {survivor: replace(old[survivor], b=old[entry].b)}, cat))

        def retain(child):
            # Count a live projection after releasing all saved choices.
            # No extra durable program is created. Without edges keep everything.
            if not edges:
                return set(first)
            live, todo = set(), [child]
            while todo:
                p = todo.pop()
                if old[p].b in live:
                    continue
                live.add(old[p].b)
                if assets[old[p].b]:
                    live.add(cat)
                for kind, d in edges[p]:
                    if kind == 1:
                        todo.append(d)
                    else:
                        live.add(d)
            return live
        held = retain(survivor)
        # Release the parent and unrelated payload, then resolve a delayed
        # child through the projected bindings using only the remaining bytes.
        outstanding = {d: first[d] for d in held}
        projection = {p: x.b for p, x in old.items() if x.b in outstanding}
        for p in closure(survivor, old):
            assert projection[p] in outstanding and headers[projection[p]] == p
            for k, key in old[p].edges:
                assert (projection[key] if k == 1 else key) in outstanding
        if edges:
            assert entry not in projection
        else:
            assert len(outstanding) == len(first)
        assert {old[p].b for p in closure(survivor, old)} <= held
        home = next(p for p in old if old[p].assets)
        added = rpool.keys() - lpool.keys()
        # No private tags on the wire. Re-authentication requires local evidence.
        wire = sum(len(rpool[k]) - (32 if mode == "rows" and k != right else 0) for k in added)
        # Reconstruct on a receiver holding only the older generation.
        # Private tags are regenerated locally (charged above only on disk).
        received = {}
        for ref in added:
            blob_bytes = rpool[ref]
            if mode == "rows" and ref != right:
                public = blob_bytes[:65] + blob_bytes[97:]
                local_tag = hmac.digest(b"second model only", public, "sha256")
                blob_bytes = public[:65] + local_tag + public[65:]
            received[ref] = blob_bytes
        assert open_result(right, lpool | received, headers,
                           first | {k: second[k] for k in missing})[1] == {p: x.b for p, x in new.items()}
        total = sum(map(len, lpool.values()))
        extra = sum(len(rpool[k]) for k in added)
        print(mode, "objects", len(lpool), "prepare/read", total, "switch", extra,
              "shared", total - sum(len(lpool[k]) for k in lpool.keys() - rpool.keys()),
              "gc both", sum(map(len, versions.values())), "wire", wire, "fetch", delta + wire,
              "survivor", sum(first[k] for k in held), "other G", len((held & headers.keys()) -
                  {old[p].b for p in closure(survivor, old)}),
              "asset user", sum(first[k] for k in retain(home)), "us", micros(lambda: encode(a)), micros(launch))
    print("PASS")


if __name__ == "__main__":
    temp = Path(sys.argv[1])
    installed = (temp / "garden/_build/apps/init.bin").read_bytes()[24:56]
    measure(temp / "small", ("Bfirst", "Bsecond"), installed)
    measure(temp / "desktop", ("one", "two"), installed)
