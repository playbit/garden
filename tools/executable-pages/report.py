"""Check the measured populations and compare final linked RX page contents."""
from collections import Counter, defaultdict
from hashlib import sha256
from statistics import median
from struct import unpack_from, iter_unpack
import sys

from run import P, roles, clients, binary, files
from link import variants, read_map, inputs

PAGE = 4096
systems = roles + ["init"]


def relocated(elf, base, raw):
    # Diagnostic only. Erase whole relocation sites, including opcodes.
    # SHT_RELA and Elf64_Rela in the --emit-relocs sidecar.
    data = elf.read_bytes()
    shoff = unpack_from("<Q", data, 40)[0]
    count = unpack_from("<H", data, 60)[0]
    masked = bytearray(raw)
    n = 0
    for i in range(count):
        _, kind, _, _, start, size = unpack_from("<IIQQQQ", data, shoff + 64 * i)
        if kind == 4:
            for addr, info, _ in iter_unpack("<QQq", data[start:start+size]):
                off = addr - base
                if 0 <= off < len(raw):
                    t = info & 0xffffffff
                    assert t in (257, 258, 260, 261, 273, 274, 275, 276, 277, 278,
                                 279, 280, 282, 283, 284, 285, 286, 299), t
                    width = 8 if t in (257, 260) else 4
                    masked[off:off+width] = bytes(width)
                    n += 1
    return bytes(masked), n


class Image:
    def __init__(self, name, variant):
        path = P / (name + "-" + variant)
        self.flat = path.with_suffix(".bin").read_bytes()
        self.word = unpack_from("<Q", self.flat, 56)[0]
        assert self.word <= len(self.flat)
        self.raw = self.flat[:self.word // PAGE * PAGE]
        self.base, lines = read_map(path.with_suffix(".map"))
        self.masked, self.relocs = relocated(path.with_suffix(".elf"), self.base, self.raw)
        self.text = []
        self.zeros = 0
        self.large = []
        # Uncovered bytes are linker gaps. Keep merged strings/constants
        # as payload. AArch64 mapping symbols identify header data in .text.
        tags = bytearray(b"p" * len(self.raw))
        for off, n, s in inputs(self.base, lines):
            if not 0 <= off < len(tags):
                continue
            n = min(n, len(tags) - off)
            if ":(.text" in s:
                self.text.append((off, n))
                tags[off:off+n] = b"x" * n
            else:
                assert ":(.rodata" in s, s
                tags[off:off+n] = b"d" * n
                if n >= PAGE and not any(self.raw[off:off+n]):
                    self.zeros += n
                elif n >= PAGE and not s.startswith("<"):
                    self.large.append((hex(self.base + off), n))
        # The entry's two data intervals lie between the three $x markers.
        markers = []
        for line in lines:
            f = line.split()
            if len(f) == 5 and f[-1] in ("$x", "$d"):
                markers.append((int(f[0], 16) - self.base, f[-1]))
        for (a, m), (b, _) in zip(markers, markers[1:]):
            if m == "$d" and 0 <= a < len(tags) and tags[a] == ord("x"):
                tags[a:b] = b"d" * (b - a)
        assert len(tags) == len(self.raw) and tags[:64] == b"x"*4 + b"d"*12 + b"x"*4 + b"d"*44
        self.tags = bytes(tags)


def pages(images, names, attr="raw", size=PAGE, present=None, same_va=False):
    # Count across different binaries only. Retain the largest multiplicity
    # in any one binary, so repeated pages inside one earn no credit.
    groups = defaultdict(list)
    totals = Counter()
    for name in names:
        image = images[name]
        data = getattr(image, attr)
        for pos in range(0, len(data)-size+1, size):
            if present is not None and pos // size not in present[name]:
                continue
            piece = data[pos:pos+size]
            tags = image.tags[pos:pos+size]
            if not any(image.raw[pos:pos+size]):
                kind = "zero"
            elif b"x" in tags:
                kind = "mixed" if b"d" in tags else "code"
            else:
                kind = "data" if b"d" in tags else "pad"
            totals[kind] += 1
            groups[(image.base + pos if same_va else None, piece)].append((name, pos, kind))
    matches = Counter()
    for group in groups.values():
        counts = Counter(name for name, _, _ in group)
        kinds = set(k for _, _, k in group)
        matches[next(iter(kinds)) if len(kinds) == 1 else "mixed"] += len(group) - max(counts.values())
    return totals, +matches


def layout(images, names):
    totals, matches = pages(images, names)
    tags = b"".join(images[k].tags for k in names)
    print("  pages", sum(totals.values()), dict(totals), "matches", dict(matches),
          "bytes x/d/p", *(tags.count(t) for t in b"xdp"),
          "flat", sum(len(images[k].flat) for k in names),
          "backing", sum((len(images[k].flat)+PAGE-1)//PAGE for k in names),
          "zero sections", sum(images[k].zeros for k in names),
          "relocs", sum(images[k].relocs for k in names))
    # First earlier copy wins. Count breaks in contiguous file offsets.
    first = {}
    cuts = hits = 0
    for name in names:
        raw = images[name].raw
        prev = None
        for pos in range(0, len(raw), PAGE):
            loc = first.setdefault(raw[pos:pos+PAGE], (name, pos))
            hits += int(loc != (name, pos))
            if prev and loc != (prev[0], prev[1] + PAGE):
                cuts += 1
            prev = loc
    print("  matches including within binaries", hits, "extra ranges", cuts)
    print("  same VA", dict(pages(images, names, same_va=True)[1]),
          "masked", dict(pages(images, names, "masked")[1]),
          "16K", dict(pages(images, names, size=16384)[1]))
    for attr in ("raw", "masked"):
        sections = defaultdict(Counter)
        for name in names:
            image = images[name]
            for a, n in image.text:
                sections[getattr(image, attr)[a:a+n]][name] += 1
        print(" ", attr, "repeated text section bytes",
              sum(len(s)*(sum(c.values())-max(c.values())) for s, c in sections.items()))


def snapshot(path, names, images, times):
    base, = {images[k].base for k in names}
    ids = {sha256(images[k].flat).digest(): k for k in names}
    unique = [images[k].raw for k in dict.fromkeys(names)]
    duplicate_count = sum(len(x)//PAGE for x in unique) - len({
        x[i:i+PAGE] for x in unique for i in range(0, len(x), PAGE)})
    cells = []
    records = Counter()
    for line in path.read_text().splitlines():
        if not line.startswith("A9 "):
            continue
        _, key, *values = line.split()
        records[key] += 1
        if key == "cell":
            slot, obj, length, shared, writers = map(int, values[:5])
            assert writers == 0
            c = dict(obj=obj, length=length, shared=shared, task=[], object=[], runtime=[])
            cells.append(c)
        elif key in ("task", "object", "runtime"):
            c[key].extend(None if x == "-" else int(x) for x in values)
        elif key == "digest":
            c["name"] = ids[bytes(map(int, values))]
        elif key == "page":
            assert int(values[0]) == PAGE
        elif key == "scan":
            n, h, cmp = map(int, values)
            times["hash"].append(h/n)
            times["compare"].append(cmp/n)
        elif key == "map":
            va, size, ns = map(int, values)
            times["map" if va == base else "runtime"].append(ns)
        elif key == "index":
            collisions, elapsed = map(int, values)
            times[path.stem.rsplit("-", 1)[0] + " index"].append(elapsed)
            assert collisions == duplicate_count
        elif key == "reap":
            # cell_finish reaps the stopped task. vm_destroy can call
            # vm_reap again with the reaped flag already set.
            assert path.name.startswith("retire-")
            if records[key] == 1:
                times["reap"].append(int(values[0]))
        elif key == "scratch":
            for op, ns in zip(("view", "restore", "discard"), values):
                times[op].append(int(ns))
    assert records["index"] == records["scan"] == 6 and records["scratch"] == 32
    assert records["page"] == 1
    if path.name.startswith("retire-"):
        assert records["reap"] >= 1
    assert Counter(c["name"] for c in cells) == Counter(names), path
    present = defaultdict(set)
    frames = set()
    objects = {}
    runtime = []
    tasks = []
    for c in cells:
        name = c["name"]
        im = images[name]
        assert c["length"] == len(im.flat) and c["shared"] == len(im.raw)
        assert len(c["task"]) == len(c["object"]) == len(im.raw) // PAGE
        assert len(c["runtime"]) == 1 and all(c["object"])
        assert objects.setdefault(name, (c["obj"], c["object"])) == (c["obj"], c["object"])
        frames.update(c["object"])
        runtime += [x for x in c["runtime"] if x]
        for i, pfn in enumerate(c["task"]):
            if pfn is not None:
                assert pfn == c["object"][i]
                present[name].add(i)
                tasks.append(pfn)
    assert len(frames) == sum(len(p) for _, p in objects.values())
    assert len(set(runtime)) == 1 and not frames.intersection(runtime)
    print(path.name, "objects", len(objects), "frames", len(frames), "task PTE", len(tasks),
          "unique", len(set(tasks)), "runtime", len(runtime), "present matches",
          dict(pages(images, objects, present=present)[1]),
          "Sketch", [sum(bool(x) for x in c["task"]) for c in cells if c["name"] == "sketch"])
    return [len(present[name]) for name in dict.fromkeys(names)]


def main():
    base = {k: Image(k, "base") for k in files}
    for k, im in base.items():
        assert im.flat == binary(k).read_bytes()
        print(k, len(im.flat), im.word, len(im.raw)//PAGE, *(im.tags.count(t) for t in b"xdp"), im.large)
    for v in variants:
        images = base if v == "base" else {k: Image(k, v) for k in files}
        if v == "tables":
            tables = images
        for mode in ("draw", "mixed", "edit"):
            print(v, mode)
            layout(images, list(dict.fromkeys(systems + clients[mode])))
    for name in ("green", "square"):
        print("Sketch vs", name)
        layout(base, ["sketch", name])
        print("tables", pages(tables, ["sketch", name])[1])
    if "--static" in sys.argv:
        return
    times = defaultdict(list)
    for mode in [*clients, "tables-mixed", "tables-edit"]:
        case = mode.removeprefix("tables-")
        apps = clients[case]
        images = tables if case != mode else base
        names = systems + (["sketch"] if mode == "retire" else apps)
        rows = [snapshot(P / f"{mode}-{s}.log", names, images, times) for s in range(3)]
        print("present", dict(zip(dict.fromkeys(names), zip(*rows))))
    for k, v in times.items():
        print(k, "n, median min max ns", len(v), median(v), min(v), max(v))


if __name__ == "__main__":
    main()
