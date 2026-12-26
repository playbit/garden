"""Run in a built Garden checkout. Generated files stay under _build."""
import json
from pathlib import Path
import re
import shutil
from statistics import median
import subprocess
import sys
import tempfile

sys.path.insert(0, 'tools')
import selection

HERE = Path(__file__).resolve().parent
WORK = Path('_build/palette')
SRC = WORK / 'src'
LANG = '_build/lang'


def run(*args, **kw):
    return subprocess.run(args, check=True, text=True, stdout=subprocess.PIPE, **kw).stdout


def case(name):
    return (HERE / 'cases' / (name + '.g')).read_bytes().decode()


def colors(source):
    values = {}
    for line in source.splitlines():
        _, key, _, _, value = line.split()
        values[key.lower()] = values[value.lower()] if value == 'ACCENT' else value
    return values


BASE = case('appearance')
LINK = case('reference')
P = colors(BASE)
FIELDS = ', '.join(k + ' u32' for k in P)


def record(p=P, fields=FIELDS, named=True):
    args = ', '.join(k + ' = ' + v if named else v for k, v in p.items())
    return f'type Palette = rec {fields}\nconst PALETTE Palette = Palette {{ {args} }}\n'


REC = record()
REF = 'const ACCENT u32 = 0x2F6FD0\n' + record(P | dict(accent='ACCENT', highlight='ACCENT'))


def prepare():
    shutil.copytree('src', SRC, dirs_exist_ok=True)
    shutil.copy(HERE / 'trial.g', SRC)
    (SRC / 'trial').mkdir(exist_ok=True)
    shutil.copy(HERE / 'delivery.g', SRC / 'trial')
    shutil.copy(HERE / 'agreement.g', SRC / 'trial')


def overlay(adapter):
    unit = Path('src/sys/compiler/unit.g').read_text()
    marker = '  if mode == Named || mode == Whole then report'
    assert unit.count(marker) == 1
    hook = '  if mode == Whole then {\n    status_read = ' + adapter + '\n    return 0\n  }\n'
    unit = unit.replace(marker, hook + marker)
    for file in ['read.g', 'scalars.g', 'record.g']:
        unit += '\n' + (HERE / file).read_text()
    (SRC / 'sys/compiler/unit.g').write_text(unit)


def build(entry):
    folder = WORK / entry
    folder.mkdir(exist_ok=True)
    deps = folder / 'app.deps'
    c = folder / 'app.g.c'
    c.write_text(run(LANG, 'build', SRC, entry, deps))
    run('_build/app-backend', '--direct', '_build/app.env', c, folder)
    binary = folder / 'app.bin'
    reach = run(LANG, 'check', SRC, entry)
    (folder / 'reach').write_text(reach)
    nm = re.search(r"APP_NM='([^']+)'", Path('_build/app.env').read_text())[1]
    size = run(Path(nm).with_name('llvm-size'), '-A', folder / 'app.elf')
    code = re.search(r'\.text\s+(\d+)', size)[1]
    print(entry, code, 'text', binary.stat().st_size, 'bytes', reach.count('\nfn '), 'functions', flush=True)


def tests():
    overlay('if which == 0 then scalars t tree else if which == 1 then record_value t tree else clock_value t tree')
    unit = SRC / 'sys/compiler/unit.g'
    lines = ['global which int', 'fn examples = {']
    expected = {}

    def test(label, source, result, mode=0, palette=None):
        assert label not in expected
        expected[label] = result
        lines.extend([f'  print "case {label} "',
                      f'  which = {mode}',
                      f'  let r_{label} = read_one {json.dumps(source)}',
                      f'  print "result " (r_{label} == {result}) "\\n"'])
        if result == 'OK':
            if mode == 2:
                lines.append('  assert minutes_read == -480')
            else:
                for k, v in (palette or colors(source)).items():
                    lines.append(f'  assert palette_read.{k} == {v}')

    for name in ['clock', 'forward', 'range', 'function', 'unused', 'cycle']:
        test(name, case(name), dict(range='Range', function='Shape', unused='Checker',
                                   cycle='Checker').get(name, 'OK'), 2)
    for name in ['appearance', 'reference', 'anna', 'ben', 'merged', 'type', 'color', 'overflow']:
        test(name, case(name), dict(merged='Contrast', type='Shape', color='RGB',
                                   overflow='Checker').get(name, 'OK'))
    test('changed', LINK.replace('2F6FD0', 'CC0000'), 'OK')
    test('absent', '', 'Shape')
    test('missing', BASE.split('\n', 1)[1], 'Shape')
    test('extra', BASE + 'const OTHER u32 = 1\n', 'Shape')
    test('unknown', BASE.replace('WINDOW', 'WIDNOW'), 'Shape')
    test('wrong', BASE.replace('WINDOW u32', 'WINDOW i32'), 'Shape')
    test('duplicate', BASE + BASE.splitlines()[0] + '\n', 'Checker')
    test('unbound', LINK.replace('= ACCENT', '= OUTSIDE'), 'Checker')
    test('reordered', '\n'.join(reversed(BASE.splitlines())) + '\n', 'OK')
    test('global_value', BASE.replace('const WINDOW', 'global window'), 'Shape')
    test('clock_missing', 'const HOURS int = -8\n', 'Shape', 2)
    test('clock_wrong', 'const OFFSET_MINUTES u64 = 480\n', 'Shape', 2)

    def rec(name, source, result='Shape', palette=P):
        path = WORK / ('record_' + name + '.g')
        path.write_text(source)
        check = subprocess.run([LANG, 'check', path], capture_output=True)
        assert check.returncode == int(result == 'Checker'), (name, check.stderr)
        test('rec_' + name, source, result, 1, palette)

    rev = dict(reversed(list(P.items())))
    rev_fields = ', '.join(k + ' u32' for k in rev)
    rec('full', REC, 'OK')
    rec('ref', REF, 'OK', colors(LINK))
    rec('named', record(rev), 'OK')
    rec('order', record(P, rev_fields), 'OK')
    rec('positional', record(rev, rev_fields, False), 'OK')
    rec('missing', REC.replace(', highlight = 0x00C8FF', ''))
    rec('short', REC.replace(', highlight = 0x00C8FF', '').replace(', highlight u32', ''))
    rec('extra', REC.replace('highlight u32', 'highlight u32, other u32'))
    rec('typo', REC.replace('highlight', 'highlite'))
    rec('wrong', REC.replace('highlight u32', 'highlight i32'))
    rec('padded', REC.replace('window u32', 'window byte').replace('0x1E1E1E', '1'))
    rec('handle', REC.replace('highlight u32', 'highlight rchan u32').replace(', highlight = 0x00C8FF', ''), 'Checker')
    rec('cap', REC.replace('highlight u32', 'highlight cap Memory').replace(', highlight = 0x00C8FF', ''), 'Checker')
    rec('buffer', REC.replace('window u32', 'window buffer 4 byte').replace('0x1E1E1E', '"blue"'))
    rec('unused', REC + 'const EXTRA u32 = 1 / 0\n', 'Checker')
    rec('expression', REC.replace('0x00C8FF', '0x00C800 + 255'), 'OK')
    rec('bad', REC.replace('0x00C8FF', '5 / 0'), 'Checker')
    rec('dup', REC.replace('highlight =', 'sky ='), 'Checker')
    rec('unbound', REC.replace('0x00C8FF', 'MISSING'), 'Checker')
    rec('other', REC.replace('PALETTE', 'OTHER'))
    rec('missing_value', REC.splitlines()[0] + '\n')
    rec('helper', REF.replace('ACCENT u32', 'ACCENT i32'), 'Checker')
    rec('rgb', REC.replace('0x00C8FF', '0x1000000'), 'RGB')
    rec('merged', record(colors(case('merged'))), 'Contrast')
    with unit.open('a') as f:
        f.write('\n' + '\n'.join(lines) + '\n  print "done\\n"\n}\n')
    (WORK / 'expected.json').write_text(json.dumps(expected))
    build('sys.compiler.unit.examples')
    mismatch = subprocess.run([LANG, 'check', SRC, 'trial.agreement.mismatch'],
                              capture_output=True, text=True)
    assert mismatch.returncode == 1 and 'expected Palette, got Swapped' in mismatch.stderr, mismatch
    build('trial.agreement.probe')
    build('trial.agreement.close')


def start(entry):
    name = 'start_' + entry.split('.')[-1]
    with (SRC / 'trial.g').open('a') as f:
        f.write(f'''
fn {name} = {{
  let start = cpuTicks ()
  let child = try spawn prog {entry} ()
  assert try await child == 0
  print "start_ticks " start " hz " (cpuHz ()) "\\n"
}}
''')
    build('trial.' + name)


DELIVERY = 'trial.delivery.'
UNIT = 'sys.compiler.unit.'
PAIRS = {
    'defaults': ('trial.start_baseline', 'trial.baseline'),
    'fixed': (DELIVERY + 'start_fixed', DELIVERY + 'fixed'),
    'live': (DELIVERY + 'start_live', DELIVERY + 'live'),
    'scalars': ('trial.start_scalars_display', UNIT + 'scalars_display'),
    'record': ('trial.start_record_display', UNIT + 'record_display'),
    'checked': (UNIT + 'checked_sender', DELIVERY + 'live'),
}


def programs():
    build('trial.baseline')
    start('trial.baseline')
    for name in ['fixed', 'start_fixed', 'live', 'start_live']:
        build(DELIVERY + name)
    for name, adapter, a, b in [('scalars', 'scalars', BASE, LINK), ('record', 'record_value', REC, REF)]:
        overlay(adapter + ' t tree')
        with (SRC / 'sys/compiler/unit.g').open('a') as f:
            f.write(f'\nconst A str = {json.dumps(a)}\nconst B str = {json.dumps(b)}\n')
            f.write((HERE / 'reader.g').read_text().replace('local_display', name + '_display'))
        entry = UNIT + name + '_display'
        build(entry)
        start(entry)
        if name == 'scalars':
            build(UNIT + 'checked_sender')


def boot(root, child=None):
    # Expose only the one or two selected binaries to this machine.
    with tempfile.TemporaryDirectory(dir=WORK) as folder:
        share = Path(folder)
        shutil.copy(WORK / root / 'app.bin', share / 'root.bin')
        option = ''
        if child:
            parent = WORK / root / 'app.bin'
            target = WORK / child / 'app.bin'
            rows = selection.selection(parent, {}, [], {child: target})
            assert len(rows) == 2
            shutil.copy(target, share / 'child.bin')
            option = selection.word(0, [(Path(name), *row[1:]) for name, row in
                                        zip(['root.bin', 'child.bin'], rows)])
        cmdline = ('console=hvc0 share=garden driver_async_probe=virtio-pci '
                   f'cellshare=2 {option} -- /garden/root.bin')
        log = run('_build/vzrun', '_build/linux/Image', WORK / 'image.cpio', cmdline,
                  '2048', '4', f'share={share.resolve()}', 'disk=_build/store.img',
                  'incognito=1', 'timeout=60', stderr=subprocess.STDOUT)
        assert 'all cells exited' in log and 'cell 0: exit 0:' in log, log
        if child:
            assert 'cell 1: exit 0:' in log, log
        return log


def screens(log, want):
    actual = re.findall(r'display -480 (.+)', log)
    assert actual == [' '.join(str(int(v, 16)) for v in p.values()) for p in want], log


def verify():
    log = boot(UNIT + 'examples')
    expected = json.loads((WORK / 'expected.json').read_text())
    assert re.findall(r'case (\w+) ', log) == list(expected), log
    assert log.count('result true') == len(expected) and 'never run' not in log, log
    first = log.index('case clock')
    print(log[first:log.index('done\n', first)])
    screens(boot('trial.baseline'), [P])
    screens(boot('trial.agreement.close', DELIVERY + 'live'), [P, P])
    log = boot('trial.agreement.probe', DELIVERY + 'fixed')
    screens(log, [P | dict(window=P['text'], text=P['window'])])
    assert 'probe done' in log
    print(len(expected), 'documents, defaults, immediate closure and entry controls passed')


def measure(name):
    log = boot(*PAIRS[name])
    (WORK / (name + '.log')).write_text(log)
    start, hz = map(int, re.search(r'start_ticks (\d+) hz (\d+)', log).groups())
    ready = int(re.search(r'ready_ticks (\d+)', log)[1])
    rss = list(map(int, re.findall(r'VmHWM:\s+(\d+) kB', log)))
    assert len(rss) == 2 and ready >= start, log
    want = [P]
    elapsed = 0
    if name not in ('defaults', 'fixed'):
        want.append(colors(LINK))
        elapsed = int(re.search(r'updates_ns (\d+) count 1000\b', log)[1]) / 1000
    screens(log, want)
    if name == 'live':
        assert 'received 1003 applied 1001' in log, log
    if name == 'checked':
        assert 'received 1001 applied 1001' in log, log
    return [round((ready - start) * 1e6 / hz, 2), elapsed, *rss]


def samples(n):
    rows = {name: [] for name in PAIRS}
    for i in range(n):
        for name in list(PAIRS)[::1 if i % 2 == 0 else -1]:
            result = measure(name)
            print(name, *result, flush=True)
            rows[name].append(result)
    print('median [min, max] for cold us, warm ns, child and parent VmHWM KiB')
    for name, data in rows.items():
        print(name, *((median(col), min(col), max(col)) for col in zip(*data)))


if __name__ == '__main__':
    if sys.argv[1:] == ['build']:
        prepare()
        run('gmake', '-f', 'Makefile', '-f', HERE / 'image.mk', 'palette-image')
        tests()
        programs()
    elif sys.argv[1:] == ['run']:
        verify()
        samples(11)
    else:
        sys.exit('usage: compare.py build | run')
