"""Static N7 experiment. Choose from one object at a time, then compare exact results."""
from dataclasses import dataclass
from hashlib import sha256
import struct
import sys

from collect import DESKTOP, OUT, SERVICES, TOOLS, WORLD

sys.path.insert(0, str(TOOLS.parent))
import native

PAGE = 4096
FONT = ('truetype.open', 'truetype.glyph', 'truetype.advance', 'truetype.flatten')
TEXT = FONT + ('opentype.plan', 'substitute.apply', 'position.apply')


def rounded(size, unit=PAGE):
    return (size + unit - 1) // unit * unit


@dataclass(frozen=True)
class Group:
    target: bytes
    members: tuple  # (checked identity, offset, length) in layout order
    imports: tuple
    private: tuple
    data: bytes

    def code(self):
        return sum(size for _, _, size in self.members)


@dataclass
class Image:
    flat: bytes
    group: Group | None


def branch(pc, target, link):
    delta = target - pc
    assert delta % 4 == 0 and -(1 << 27) <= delta < (1 << 27)
    word = (0x94000000 if link else 0x14000000) | ((delta // 4) & 0x3ffffff)
    assert pc + 4 * ((word & 0x1ffffff) - (word & 0x2000000)) == target
    return word


@dataclass
class Input:
    flat: bytes
    table: dict
    elf: bytes
    funcs: dict
    names: list
    text: bytes
    end: int
    identity: dict


def read_input(label):
    def read(ext):
        return (OUT / (label + ext)).read_bytes()

    flat = read('.bin')
    table = {}
    for line in read('.nm').splitlines():
        addr, size, _, name = line.split()
        table[name] = int(addr, 16), int(size, 16)
    start = table[b'cell_main'][0] - table[b'__binary_start'][0]
    elf = read('.o')
    funcs, names, text, end = native.read_functions(elf, flat, start)
    assert 0 < start < start + end <= struct.unpack_from('<Q', flat, 56)[0]
    checked = {}
    for line in read('.ids').splitlines():
        num, name, plan, relative, digest = line.split()
        checked[b'cell_main' if num == b'1' else b'g' + num] = (name, plan, relative, digest)

    # A job-local symbol only joins two records within this build.
    identity = {}
    address = start
    for i, (raw, _) in funcs.items():
        assert table[names[i]] == (table[b'__binary_start'][0] + address, len(raw))
        address += len(raw)
        if names[i] in checked:
            identity[i] = checked[names[i]]
    return Input(flat, table, elf, funcs, names, text, end, identity)


def select(job, roots, cut_stack=True):
    funcs, names, identity = job.funcs, job.names, job.identity
    todo = []
    for root in roots:
        matches = [i for i, record in identity.items() if record[0] == b'std.text.' + root.encode()]
        if not matches:
            return None
        assert len(matches) == 1
        todo.extend(matches)

    # A call to app_stack can embed a slot from the enclosing program.
    # Leave that body and anything reachable only through it private.
    private = set()
    if cut_stack:
        for i, (_, edges) in funcs.items():
            if any(k == 283 and names[s] == b'app_stack' for _, k, s, _ in edges):
                private.add(i)
    assert not private.intersection(todo)
    # Close over remaining calls, including helpers outside std.text.
    # Fail the experiment on any unsupported dependency in a candidate.
    targets = {}
    selected, imports, literals = set(), set(), set()
    while todo:
        i = todo.pop()
        if i in selected:
            continue
        selected.add(i)
        assert i in identity and len(bytes.fromhex(identity[i][3].decode())) == 32
        raw, edges = funcs[i]
        for p, kind, s, a in edges:
            if kind == 283:
                assert a == 0
                if s in private:
                    name = identity[s][0]
                    assert len(bytes.fromhex(identity[s][3].decode())) == 32
                    assert name not in targets or targets[name] == s
                    targets[name] = s
                elif s in funcs:
                    todo.append(s)
                else:
                    imports.add(names[s])
            else:
                literal = native.diagnostic(raw, edges, names, job.text, job.end, p, kind, s, a)
                assert literal is not None, (identity[i], names[s], a)
                literals.add(literal)
    return selected, targets, imports, literals


def choose(label, roots=TEXT, *, cut_stack=True):
    job = read_input(label)
    flat, table, text = job.flat, job.table, job.text
    funcs, names, identity = job.funcs, job.names, job.identity
    if cut_stack and roots == TEXT:
        pairs = [s for _, edges in funcs.values() for _, k, s, _ in edges if k == 275]
        print(label, len(flat), 'flat bytes, address pairs (literal, function, global)',
              pairs.count(3), sum(s in funcs for s in pairs), sum(s != 3 and s not in funcs for s in pairs))
    choice = select(job, roots, cut_stack)
    if not choice:
        return Image(flat, None)
    selected, targets, imports, literals = choice

    offsets, pool = {}, {}
    pos = 0
    for i in sorted(selected, key=identity.get):
        offsets[i] = pos
        pos += len(funcs[i][0])
    assert len({identity[i] for i in selected}) == len(selected)
    for literal in sorted(literals):
        pool[literal] = pos
        pos += len(literal)
    assert not imports & targets.keys()
    stub = {name: 4 * j - PAGE for j, name in enumerate(sorted(imports | targets.keys()))}
    assert 0 < len(stub) <= PAGE // 4
    symbols = names.copy()
    for name, i in targets.items():
        symbols[i] = name
    obj = {i: funcs[i] for i in selected}, {i: i for i in selected}, symbols, text
    data = native.layout(obj, offsets, stub, pool, rounded(pos))
    members = tuple((identity[i], offset, len(funcs[i][0])) for i, offset in offsets.items())
    bindings = tuple(identity[targets[name]] for name in sorted(targets))
    group = Group(flat[20:56], members, tuple(stub), bindings, bytes(data))

    incoming, exports = check_branches(flat, table, funcs, names, offsets, stub, targets)
    print(label, 'group', len(selected), group.code(), 'names', sum(map(len, literals)),
          'pad', len(data) - pos, 'stub', len(stub) * 4, 'incoming', incoming, exports,
          sha256(data).hexdigest())
    return Image(flat, group)


def check_branches(flat, table, funcs, names, offsets, stub, targets):
    # Check the edges crossing the cut. Use the control addresses for
    # private sites and SDK targets and place the group just past the
    # control for range checks only. No executable is assembled.
    base = table[b'__binary_start'][0]
    placement = base + rounded(len(flat)) + PAGE
    for name, slot in stub.items():
        symbol = names[targets[name]] if name in targets else name
        branch(placement + slot, table[symbol][0], False)
    incoming, exports = 0, set()
    for i, (_, edges) in funcs.items():
        if i in offsets:
            continue
        for p, kind, s, a in edges:
            if s in offsets:
                assert kind == 283 and a == 0
                pc = table[names[i]][0] + p
                word, = struct.unpack_from('<I', flat, pc - base)
                assert word == branch(pc, table[names[s]][0], True)
                branch(pc, placement + offsets[s], True)
                incoming += 1
                exports.add(s)
    assert incoming > 0
    return incoming, len(exports)


def compare(label, images, *, force=None):
    # Repeated starts already reuse the frozen object. Retain all original
    # constants and leave enough slack to move by whole guest pages only.
    unique = {image.flat: image for image in images}
    groups = set()
    flat = grouped = flat64 = grouped64 = separate64 = count = unused = 0
    for image in unique.values():
        size = len(image.flat)
        flat += rounded(size)
        flat64 += rounded(size, 65536)
        if image.group:
            group = force or image.group
            groups.add(group)
            count += 1
            unused += group.code() - image.group.code()
            size -= image.group.code() // PAGE * PAGE
        separate64 += rounded(size, 65536)
        if image.group:
            size += PAGE  # one private branch page in this Image
        grouped += rounded(size)
        grouped64 += rounded(size, 65536)
    grouped += sum(len(g.data) for g in groups)
    extra64 = sum(rounded(len(g.data), 65536) for g in groups)
    metadata = 2 * 64 * count  # assumed packed records, no wire format
    print(label, 'bytes', sum(map(len, unique)), 'images/users/groups', len(unique), count, len(groups),
          'flat/grouped/metadata/saved', flat, grouped, metadata, flat - grouped - metadata,
          '64K saved', flat64 - grouped64 - extra64 - metadata, 'separate',
          flat64 - separate64 - count * 65536 - extra64 - metadata, 'unused', unused)


def stack_difference(a, b):
    assert a.members == b.members and a.imports == b.imports
    differences = [p for p in range(0, len(a.data), 4) if a.data[p:p + 4] != b.data[p:p + 4]]
    pc, = differences
    key, base, _ = next(item for item in a.members if item[1] <= pc < item[1] + item[2])
    words = [struct.unpack_from('<I', g.data, pc)[0] for g in (a, b)]
    print('full group difference', key, pc - base, [hex(w) for w in words])


def revisions(a, b):
    def by_name(group):
        return {key[0]: key[3] for key, _, _ in group.members}

    old, new = by_name(a), by_name(b)
    assert len(old) == len(new) == len(a.members) == len(b.members) and old.keys() == new.keys()
    callee = b'std.text.truetype.be'
    assert old[callee] != new[callee] and a.data != b.data
    print('be', old[callee], new[callee], 'changed hashes', sum(old[k] != new[k] for k in old))
    pages = {a.data[p:p + PAGE] for p in range(0, len(a.data), PAGE)}
    print('pages also in old revision',
          sum(b.data[p:p + PAGE] in pages for p in range(0, len(b.data), PAGE)))


def main():
    builds = (*DESKTOP, WORLD, 'local', 'sketch.changed', 'sys.home.changed', 'wide')
    print('Full closure')
    full = {label: choose(label, cut_stack=False) for label in DESKTOP}
    stack_difference(full['sketch'].group, full['sys.home'].group)
    print('Leave app_stack callers private')
    images = {label: choose(label) for label in builds}
    print('Font only')
    fonts = {label: choose(label, FONT) for label in (*DESKTOP, WORLD)}
    sketch, home = images['sketch'], images['sys.home']
    local = images['local']
    changed, updated = images['sketch.changed'], images['sys.home.changed']
    assert sketch.flat != local.flat and sketch.group == home.group == local.group
    assert changed.group == updated.group and changed.group != sketch.group
    revisions(sketch.group, changed.group)
    assert all(images[k].group == sketch.group for k in DESKTOP if k not in SERVICES)
    assert all(not images[k].group and not fonts[k].group for k in SERVICES)
    print('stub targets', sketch.group.imports)

    # The widened World build supplies only the group's bytes. Check
    # that its extra members really are absent from the stock application.
    world = fonts[WORLD]
    wide = images['wide'].group
    assert not images[WORLD].group and wide == sketch.group
    assert world.group == fonts['sketch'].group == choose('wide', FONT).group
    assert world.group.private == wide.private
    assert {key for key, _, _ in world.group.members} <= {key for key, _, _ in wide.members}
    assert world.group.imports == wide.imports and world.group.target == wide.target
    extra = {key for key, _, _ in wide.members} - {key for key, _, _ in world.group.members}
    original = {tuple(row.split()[1:]) for row in (OUT / (WORLD + '.ids')).read_bytes().splitlines()}
    assert not extra & original

    compare('full pair', [full['sketch'], full['sys.home']])
    compare('full mixed', list(full.values()))
    compare('one', [sketch])
    compare('repeat', [sketch, sketch])
    compare('pair', [sketch, home])
    compare('local', [sketch, local])
    compare('callee', [sketch, changed])
    compare('overlap', [sketch, local, changed])
    compare('two pairs', [sketch, home, changed, updated])
    idle = [images[k] for k in (*SERVICES, 'sys.compositor', 'sys.home')]
    compare('idle', idle)
    compare('working', idle + [sketch])
    compare('working during update', idle + [sketch, changed])
    compare('mixed', [images[k] for k in DESKTOP])
    compare('mixed font', [fonts[k] for k in DESKTOP])
    compare('display', [images[WORLD], images['sys.gpu']])
    compare('display font', [world, images['sys.gpu']])
    compare('display wide', [world, images['sys.gpu']], force=wide)


if __name__ == '__main__':
    if not __debug__:
        raise SystemExit('Enable Python assertions')
    main()
