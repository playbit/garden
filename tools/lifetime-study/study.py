"""Run inside an exported Garden tree. Each preparation gets a fresh profile."""
from pathlib import Path
import os
import re
import shutil
import subprocess
import sys
import time
import uuid

B = Path.cwd() / '_build'
here = Path(__file__).resolve().parent
mode = sys.argv[1]
out = Path(sys.argv[2]).resolve()
profile = out / 'profile'
name = 'life' + uuid.uuid4().hex[:7]
link = B / (name + '.store.img')
console = B / (name + '.console')


def garden(command, *args, stdin=None):
    result = subprocess.run([B / 'garden', command, '-n', name, *args],
                            env=dict(os.environ, GARDEN_PROFILE=str(profile)),
                            input=stdin, text=True, capture_output=True, timeout=240)
    if result.returncode:
        raise RuntimeError(command, args, result.stdout, result.stderr)
    return result.stdout.strip()


sizes = {}


def build(ns, source):
    (out / (ns + '.g')).write_text(source)
    garden('src', 'put', 'life', ns, stdin=source)
    entry = ns + '.main'
    p = re.findall('[a-f0-9]{64}', garden('src', 'hash', 'life', entry))[1]
    path = Path(garden('src', 'build', entry, 'life').splitlines()[-1])
    trailer = path.read_bytes()[-140:]
    assert trailer[:7] == b'GRNPRG4' and trailer[8:40].hex() == p
    sizes[p] = path.stat().st_size
    print(ns, p, sizes[p], flush=True)
    (out / (ns + '.key')).write_bytes(trailer[8:72])
    return p


def log():
    return console.read_text(errors='replace')


def wait(marker):
    for _ in range(1200):
        data = log()
        if ': fault:' in data:
            raise RuntimeError(data[-1200:])
        if marker in data:
            return
        time.sleep(.05)
    raise TimeoutError(marker, log()[-1500:])


def prepare(count):
    keys = []
    for i in range(count):
        keys.append(build('revision', f'''fn main gate rchan int = {{
  let n = try recv gate
  assert std.text.inter.FONT.len == 78776
  exit (n + {i})
}}
'''))
        with (out / 'sizes').open('a') as f:
            print(sizes[keys[-1]], file=f)
        with (out / 'keys').open('a') as f:
            print(keys[-1], file=f)
    assert len(set(keys)) == count
    assert log().count('cc-service: build ') == count
    print('compiler jobs', count)


def sample(tag):
    previous = log().count('\nLIFE ')
    print(tag, garden('cells'), flush=True)
    if mode in ('managed', 'owners'):
        stats = re.findall(r'^MANAGED (.+)$', log(), re.M)
        if stats:
            print(tag, stats[-1], flush=True)
            values = list(map(int, stats[-1].split()))
            if tag == 'ended':
                assert values[0] == values[8] and values[4] == values[6] == 0
            return values
    elif mode != 'catalog':
        stats = re.findall(r'^LIFE (.+)$', log(), re.M)
        assert len(stats) == previous + 1, log()[-800:]
        print(tag, stats[-1], flush=True)
        (out / (tag + '.txt')).write_text(log().rsplit('\nLIFE ', 1)[-1])
        return list(map(int, stats[-1].split()))


def sequential(keys):
    from statistics import median
    leaf = build('leaf', 'fn main n int = exit (n + 5)\n')
    later = build('later', r'''fn main gate rchan int = {
  let n = try recv gate
  if let c = spawn prog leaf.main n then {
    assert try await c == 47
    print "LATE OK\n"
  } else print "LATE REFUSED\n"
}
''')
    source = (here / 'sequential.g.in').read_text()
    trial = build('trial', source.replace('@later@', later).replace(
        '@keys@', ''.join(keys)).replace('@count@', str(len(keys))))
    garden('src', 'abort', 'life')
    sample('before')
    jobs = log().count('cc-service: build ')
    print(garden('start', trial, 'trial'))
    wait('HOLDING')
    held = sample('holding')
    wait('PRESSURE')
    pressure = sample('pressure')
    print(garden('collect'))
    listing = garden('binaries')
    assert 'trial.later#0,' not in log() and 'LATE ' not in log()
    print('listed', leaf in listing, later in listing, sum(p in listing for p in keys))
    wait('DONE LIFE')
    time.sleep(.3)
    final = sample('ended')
    data = log()
    assert jobs == data.count('cc-service: build ')
    rows = [tuple(map(int, m)) for m in re.findall(r'SAMPLE (\d+) (\d+) (\d+) (\d+)', data)]
    for phase in (1, 2):
        group = [r for r in rows if r[0] == phase]
        print('phase', phase, len(group), 'median start and finish ns',
              median(r[2] for r in group), median(r[3] for r in group))
    failed = re.findall(r'REFUSED (\d+) (\d+)', data)
    print('refused', failed)
    assert ': fault:' not in data and 'exit code out of range' not in data
    if mode == 'catalog' and len(keys) > 32:
        assert failed == [('1', str(i)) for i in range(31, len(keys))]
        assert 'LATE REFUSED' in data
        assert [(r[0], r[1]) for r in rows] == (
            [(1, i) for i in range(1, 31)] + [(2, 0)] * 100)
    else:
        assert not failed and 'LATE OK' in data
        assert [(r[0], r[1]) for r in rows] == (
            [(1, i) for i in range(1, len(keys))] + [(2, 0)] * 100)
        if mode == 'managed':
            assert leaf not in listing
        if mode == 'managed' and final:
            assert held[4] == pressure[4] and held[6] == pressure[6] == 3
            assert held[16:20] == pressure[16:20]
            # Collection lists the cache through a new 1 MiB Memory.
            assert pressure[19] + (1 << 20) + final[20] - final[19] == pressure[4] + 9 * final[20]
            assert final[0] == len(keys) + 2 and final[1] == 101
            assert final[2] == len(keys) + 1 and final[3] == 100
        elif final:
            assert held[2] == pressure[2] and held[4] == pressure[4]
            assert held[11:15] == pressure[11:15]
            assert final[0] == len(keys) + 102 and final[7] == len(keys) + 100
            assert leaf not in listing and final[0] == final[1] and final[2] == final[4] == 0


def reference():
    source = (here / 'reference.c.in').read_text()
    for ns in ('leaf', 'sleeper', 'wide'):
        key = (out / (ns + '.key')).read_bytes()
        def octets(data):
            return '{' + ','.join(map(str, data)) + '}'
        source = source.replace(ns.upper() + '_KEY', '{' + octets(key[:32]) + ',' +
                                octets(key[32:]) + '}')
    path = Path('tests/life_ref.c')
    with path.open('x') as f:
        f.write(source)
    try:
        subprocess.run(['tools/build-app.sh', path], check=True)
    finally:
        path.unlink()


def sharing(tag, size, same):
    # Match the unique duplicate-sized pair in this fixture. A dash means
    # Linux has no present PTE in that view. Compare actual guest PFNs.
    pairs = []
    for cell in (out / (tag + '.txt')).read_text().split('A9 cell ')[1:]:
        header, runtime, task, backing = cell.splitlines()[:4]
        slot, obj, n, shared, writers = map(int, header.split()[:5])
        if n != size:
            continue
        assert writers == 0 and shared > 0
        assert task.startswith('A9 task ') and backing.startswith('A9 object ')
        pages = backing.split()[2:]
        mapped = task.split()[2:]
        assert len(pages) == len(mapped) == shared // 4096
        assert '-' not in pages and '0' not in pages
        assert mapped == pages and len(set(pages)) == len(pages)
        print(tag, slot, obj, shared, 'present', len(mapped) - mapped.count('-'),
              'tail', size - shared, runtime)
        pairs.append((obj, set(pages)))
    assert len(pairs) == 2
    (a, x), (b, y) = pairs
    assert (a == b) == same and (x == y if same else x.isdisjoint(y))
    print(tag, 'distinct RX frames', len(x | y), 'shared', len(x & y))


def concurrent(keys):
    leaf = build('leaf', 'fn main n int = exit (n + 5)\n')
    other = build('other', 'fn main n int = exit (n + 6)\n')
    font = Path('src/std/text/inter.ttf').read_bytes()
    shader = Path('src/std/paint.wgsl').read_bytes()
    sleeper = build('sleeper', f'''fn total data str -> int = {{
  var sum = 0
  for c in data {{ sum = sum + int c }}
  sum
}}
fn main n int = {{
  std.time.sleep 4sec
  assert total std.text.inter.FONT == {sum(font)}
  assert total std.paint.SHADER == {sum(shader)}
  exit (n + 5)
}}
''')
    branches = []
    for i in range(8):
        ns = f'unused{i}'
        build(ns, f'fn main n int = exit (n + {100 + i})\n')
        branches.append(f'  if n == {i} then {{ let c = try spawn prog {ns}.main n\n    exit (try await c) }}')
    build('wide', 'fn main n int = {\n' + '\n'.join(branches) + '\n  exit (n + 5)\n}\n')
    reference()
    build('survivor', r'''type In = rec target prog int, outsider prog int, gate rchan int
fn main args In = {
  let local = prog leaf.main
  if let _ = spawn prog args.outsider 42 then panic "outside binding"
  let n = try recv args.gate
  let c = try spawn prog args.target n
  assert try await c == 47
  let direct = try spawn prog local n
  assert try await direct == 47
  print "RECEIVED 47 DIRECT 47 OUTSIDE REFUSED\n"
}
''')
    parent = build('parent', r'''type Request = rec input survivor.In, owner wchan cell
fn main q Request = {
  if std.ap.equal (encode q.input.outsider) (encode (prog other.main)) then {
    print "PARENT LIVE\n"
    std.time.sleep 2sec
  }
  let deep = try spawn prog q.input.target 42
  assert try await deep == 47
  let c = try spawn prog survivor.main survivor.In { q.input.target, q.input.outsider, clone q.input.gate }
  try send q.owner c
}
''')
    def literal(p):
        return '(encode (sys.home.look.unhex "' + p + '"))'
    s = '''fn main = {
  let out, inbox = channel cell
  let trigger, gate = channel int
  let outsider = try decode prog int ''' + literal(other) + '''
  let othercell = try spawn prog outsider 42
  assert try await othercell == 48
  let child = try decode prog int ''' + literal(leaf) + '''
  let p = try decode prog parent.Request ''' + literal(parent) + r'''
  let owner = try spawn prog p parent.Request { survivor.In { child, outsider, gate }, out }
  let live = try recv inbox
  assert try await owner == 0
  print "PARENT EXITED\n"
  std.time.sleep 2sec
'''
    if mode == 'owners':
        cycle = build('cycle', (here.parents[1] / 'tests/fixtures/g4-selection.g').read_text())
        for entry in ('first', 'second', 'worker'):
            garden('src', 'build', 'cycle.' + entry, 'life')
        s = s.replace('fn main = {', f"""fn main = {{
  let report, answer = channel int
  let cycle = try decode prog wchan int {literal(cycle)}
  let test = try spawn prog cycle report
  assert try recv answer == 7
  assert try await test == 0""")
        # The first survivor still owns two rows' backing. Reopen the
        # parent, then leave both children waiting through collection.
        s += '''  let sendAgain, takeAgain = channel cell
  let wake, waitAgain = channel int
  let again = try spawn prog p "again" parent.Request { survivor.In { child, outsider, waitAgain }, sendAgain }
  let second = try recv takeAgain
  assert try await again == 0
'''
    assert len(keys) >= 17
    for i, k in enumerate(keys[:17] + keys[:1]):
        s += f'  let w{i}, r{i} = channel int\n'
        s += f'  let c{i} = try spawn prog (try decode prog rchan int {literal(k)}) r{i}\n'
    s += '  print "CONCURRENT 18\\n"\n  std.time.sleep 5sec\n'
    for i in range(18):
        s += f'  try send w{i} 10\n  assert try await c{i} == {10+i%17}\n'
    if mode == 'owners':
        s += '''  try send wake 42
  assert try await second == 0
'''
    s += r'''  try send trigger 42
  assert try await live == 0
  print "DONE EXTRA\n"
}
'''
    trial = build('extra', s)
    garden('src', 'abort', 'life')
    sample('before')
    jobs = log().count('cc-service: build ')
    print(garden('load', '_build/tests/life_ref.bin'))
    wait('REFERENCE HELD')
    held = sample('pending')
    print(garden('start', trial, 'extra'))
    wait('PARENT LIVE')
    parent_live = sample('parent')
    wait('PARENT EXITED')
    survivor = sample('survivor')
    wait('CONCURRENT 18')
    peak = sample('concurrent')
    print(garden('collect'))
    listing = garden('binaries')
    assert leaf not in listing and sleeper not in listing
    assert 'life_ref.bin#0,' not in log().split('REFERENCE HELD')[-1]
    assert 'RECEIVED 47' not in log()
    wait('EVICTED')
    shared = sample('shared')
    wait('DONE EXTRA')
    wait('REFERENCE 47')
    time.sleep(.3)
    final = sample('ended')
    assert jobs == log().count('cc-service: build ') and ': fault:' not in log()
    assert 'RECEIVED 47 DIRECT 47 OUTSIDE REFUSED' in log()
    times = re.sub(r'^(?:bedrock:|LOADS ).*\n', '', log(), flags=re.M)
    for label in ('FRESH', 'REUSE', 'PREPARE'):
        ns = re.findall(label + r' NS\n(\d+)\n', times)
        assert len(ns) == (4 if label == 'PREPARE' else 1)
        print(label, 'ns per operation', [int(t) / (25 if label == 'PREPARE' else 100) for t in ns])
    checkpoints = (held, parent_live, survivor, peak, shared, final)
    if mode == 'owners':
        assert 'G4 child: cyclic edition' in log() and 'FULL REPLY REFUSED' in log()
        assert log().count('RECEIVED 47 DIRECT 47 OUTSIDE REFUSED') == 2
        if final:
            # The reopened parent restores two images, reuses two and
            # keeps the same selection. The 18 launches add 17 of each.
            assert [peak[i] - survivor[i] for i in range(4)] == [19, 3, 17, 2]
            assert [x[0] - x[8] for x in checkpoints] == [1, 5, 3, 20, 20, 0]
            assert [x[6] for x in checkpoints] == [1, 5, 5, 22, 22, 0]
            # 20 pairs of Memory and Image plus the 22 immutable rows.
            assert shared[19] - final[19] == shared[4] + 62 * final[20]
            assert shared[18] - final[18] == 2
        assert 'STOPPED 100' in log()
        assert len(re.findall(r'^bedrock: cell \d+: stopped$', log(), re.M)) == 100
        return
    assert [x[0] - x[1] for x in checkpoints] == [2, 6, 4, 22, 22, 0]
    assert shared[14] - final[14] == shared[4] + 2 * 65536 + 47 * shared[15]
    assert final[2] == final[4] == 0
    assert final[8] == 152 and 'STOPPED 100' in log()
    assert len(re.findall(r'^bedrock: cell \d+: stopped$', log(), re.M)) == 100
    assert final[0] == 977 and final[6] == 403
    sharing('concurrent', int((out / 'sizes').read_text().split()[0]), False)
    sharing('shared', sizes[sleeper], True)


def exercise():
    keys = (out / 'keys').read_text().splitlines()
    assert len(set(keys)) == len(keys)
    if mode in ('sequential', 'catalog', 'managed'):
        sequential(keys)
    elif mode in ('concurrent', 'owners'):
        concurrent(keys)
    else:
        raise ValueError(mode)


def run():
    if not __debug__:
        raise RuntimeError('The study needs Python assertions')
    if mode == 'prepare':
        profile.mkdir(parents=True)
        with (profile / 'disk.img').open('xb') as f:
            f.truncate(2 << 30)
    link.symlink_to(profile / 'disk.img')
    try:
        print(garden('boot', 'offscreen=1', 'service=0', 'gateway=0', 'source=1',
                     'network=0', '_build/apps/gateway.g.bin', '_build/apps/source.bin'))
        if mode == 'prepare':
            shutil.copytree('src', profile / 'src', ignore=shutil.ignore_patterns('.base'))
            garden('src', 'import', profile / 'src')
            garden('src', 'open', 'main', 'life')
            prepare(int(sys.argv[3]))
        else:
            exercise()
    finally:
        try:
            if console.exists():
                (out / (name + '.log')).write_text(log())
            garden('halt')
        finally:
            link.unlink()


if __name__ == '__main__':
    run()
