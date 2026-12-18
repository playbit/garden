"""Run from the Garden root after gmake. Use a disposable worktree."""
from pathlib import Path
import hashlib
import json
import runpy
import shutil
import struct
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, 'tests/compiler')
import linker
import suite
import test
import execution

OUT = Path('_build/size')
APPS = ('tests.hello', 'sys.quic', 'sketch', 'sys.home', 'sys.gateway', 'sys.gpu',
        'sys.vault', 'sys.compositor', 'n7.home', 'tests.compiler.printers')
TIMED = APPS[:4]
linker.MAKE += ['-f', HERE / 'study.mk']


def prepare():
    OUT.mkdir(exist_ok=True)
    suite.OUT.mkdir(parents=True, exist_ok=True)
    groups = HERE.parent / 'groups'
    subprocess.run(linker.MAKE + ['-f', groups / 'study.mk', f'study_tools={groups}',
                                  'linker-input', test.BUILD / 'target.bin', test.BUILD / 'export',
                                  '_build/groups/export'], check=True)
    # Rebuild the historical Home source alongside today's Home.
    old = OUT / 'n7'
    old.mkdir(exist_ok=True)
    archive = subprocess.check_output(['git', 'archive', 'be30376c', 'src'])
    subprocess.run(['tar', '-x', '-C', old], input=archive, check=True)
    shutil.copy('src/sys/platform.g', old / 'src/sys/platform.g')
    for app in APPS:
        args = [old / 'src', 'sys.home.main'] if app == 'n7.home' else ['src', app + '.main']
        path = OUT / (app + '.in')
        with (OUT / (app + '.ids')).open('wb') as ids:
            subprocess.run(['_build/groups/export', '--program', *args, path], stdout=ids, check=True)
        subprocess.run([suite.EXPORT, '--program', *args, OUT / 'check.in'], check=True)
        assert (OUT / 'check.in').read_bytes() == path.read_bytes()
        obj = suite.OUT / (app + '.control.o')
        with obj.with_suffix('.c').open('wb') as output:
            subprocess.run(['_build/lang', 'build', *args], stdout=output, check=True)
        elf = suite.hello.link(obj, control=True)
        subprocess.run([suite.hello.LLVM / 'llvm-objcopy', '-O', 'binary', elf,
                        OUT / (app + '.c.bin')], check=True)
        shutil.copy(elf.with_suffix('.map'), OUT / (app + '.c.map'))


def prototype():
    tree = OUT / 'src'
    shutil.copytree('src', tree, dirs_exist_ok=True)
    path = tree / 'sys/compiler/arm64.g'
    body = path.read_text()
    for old, new in [
        ('  saved u64,', '  saved u64,\n  restore int,'),
        ('    if l.app then frame p l true', '''    if l.app then {
      if l.restore != 0 then {
        word p (branch (l.restore - p.size))
        return
      }
      l.restore = p.size
      frame p l true
    }''')]:
        assert body.count(old) == 1
        body = body.replace(old, new)
    # The four-way return loop measures the cost of an extra branch
    # in a minimum frame. Also try keeping such frames unchanged.
    if '--large' in sys.argv:
        body = body.replace('      l.restore = p.size', '      if l.frame > 16 then l.restore = p.size')
    path.write_text(body)
    subprocess.run(linker.MAKE + [OUT / 'compiler.bin'], check=True)


def session(action):
    # Keep the test driver's boot, channel, shutdown and fault checks.
    driver = Path(test.__file__).read_text()
    old = '/garden/_build/tests/compiler.g.bin'
    assert driver.count(old) == 1
    path = OUT / 'candidate.py'
    path.write_text(driver.replace(old, '/garden/_build/size/compiler.bin'))
    candidate = runpy.run_path(str(path))['session']
    test.session(lambda a: candidate(lambda b: action([a, b]), batch=True), batch=True)


def objects(name):
    return [Path(p).read_bytes() for p in (linker.DIR / name).read_text().splitlines()]


def collect(peers):
    sdk = objects('objects')
    files = sdk + [b''] + objects('support')
    target = (test.BUILD / 'target.bin').read_bytes()
    page = (linker.DIR / 'runtime.bin').read_bytes()
    for app in APPS:
        path = OUT / (app + '.in')
        control = (OUT / (app + '.c.bin')).read_bytes()
        for peer, tag in zip(peers, ('base', 'one')):
            image, _ = linker.compare(peer, target, path, files, page)
            assert image[-140:] == control[-140:]
            prefix = str(OUT / (app + '.' + tag))
            Path(prefix + '.bin').write_bytes(image)
            shutil.copy(OUT / 'control.map', prefix + '.map')
            shutil.copy(linker.DIR / 'control.nm', prefix + '.nm')
            shutil.copy(linker.DIR / f'{len(sdk)}.o', prefix + '.o')
            print(app, tag, len(image), hashlib.sha256(image).hexdigest(), flush=True)


def historical():
    # Price the qualification-era coroutine object alone. Static links
    # only, never run old runtime code in the execution comparison.
    source = subprocess.check_output(['git', 'show', 'be30376c:tests/compiler/coro.c'])
    (OUT / 'n7-coro.c').write_bytes(source)
    subprocess.run(linker.MAKE + [OUT / 'n7-coro.o'], check=True)
    page = (linker.DIR / 'runtime.bin').read_bytes()
    for app in ('sys.quic', 'sketch', 'n7.home'):
        files = objects('objects') + [(OUT / (app + '.base.o')).read_bytes()] + objects('support')
        current, _ = linker.control(files, page, False)
        assert current == (OUT / (app + '.base.bin')).read_bytes()
        files[files.index((test.BUILD / 'coro.o').read_bytes())] = (OUT / 'n7-coro.o').read_bytes()
        old, _ = linker.control(files, page, False)
        print(app, 'historical SDK object', len(old), 'current', len(current))


def timings(peers):
    target = (test.BUILD / 'target.bin').read_bytes()
    page = (linker.DIR / 'runtime.bin').read_bytes()
    # Same object order as linker.compare, including the generated object slot.
    bundle = linker.bundle(objects('objects') + [b''] + objects('support'))
    for sample in range(11):
        i = sample % len(TIMED)
        for app in TIMED[i:] + TIMED[:i]:
            data = (OUT / (app + '.in')).read_bytes()
            writer = any((op == 71 and site == 3) or (op == 37 and 125 <= ident <= 139)
                         for op, site, ident in struct.iter_unpack('<HHH10x', data[8:]))
            spaces = any(data[j] == 88 for j in range(8, len(data), 16))
            for index in (sample % 2, 1 - sample % 2):
                start = time.perf_counter_ns()
                result = linker.link(peers[index], target, data, bundle, page, writer=writer and not spaces)
                ns = time.perf_counter_ns() - start
                tag = ('base', 'one')[index]
                assert result == (OUT / (app + '.' + tag + '.bin')).read_bytes()
                print(json.dumps(dict(sample=sample, app=app, tag=tag, ns=ns)), flush=True)


def execute():
    instance = runpy.run_path('tests/source-runtime.py')['instance']
    suite.OUT = OUT
    for app in (*TIMED, 'sys.gateway', 'sys.gpu'):
        for tag, suffix in [('base', ''), ('one', '.control')]:
            shutil.copy(OUT / f'{app}.{tag}.bin', OUT / f'src.{app}.main{suffix}.bin')
    # The original script labels the .control file "C". Here this
    # slot runs the second native image.
    for sample in range(11):
        for suffix in (('', '.control') if sample % 2 else ('.control', '')):
            execution.trial(instance, sample, suffix)


def fixtures(peers):
    target = (test.BUILD / 'target.bin').read_bytes()
    page = (linker.DIR / 'runtime.bin').read_bytes()
    files = objects('objects') + [b''] + objects('support')
    for app, args in [('bench', ['_build/quic-vector-src/tree', 'tests.quic_bench.main']),
                      ('returns', [HERE / 'returns.g'])]:
        path = OUT / (app + '.in')
        subprocess.run([suite.EXPORT, '--program', *args, path], check=True)
        for peer, tag in zip(peers, ('base', 'one')):
            image, _ = linker.compare(peer, target, path, files, page)
            (OUT / f'{app}.{tag}.run').write_bytes(image)
            print(app, tag, len(image), flush=True)
    for tag in ('base', 'one'):
        log = boot(OUT / f'tests.compiler.printers.{tag}.bin')
        assert 'abc -17 250 true 1.25!' in log
    for case in [*suite.layouts(), *suite.scalars(), *suite.byte_ops()]:
        if case.name not in ('layout.inline_returns', 'layout.large_frame', 'layout.tails',
                             'layout.fixed_index', 'layout.slice_bounds', 'layout.buffer_full',
                             'scalar.add', 'scalar.zero', 'bytes.precedence'):
            continue
        path = OUT / (case.name + '.in')
        subprocess.run([suite.EXPORT, '--program', *case.args, path], check=True)
        for peer, tag in zip(peers, ('base', 'one')):
            image, _ = linker.compare(peer, target, path, files, page)
            binary = OUT / f'{case.name}.{tag}.run'
            binary.write_bytes(image)
            log = boot(binary, case.output[-1] == suite.FAULT)
            suite.output(log, case.output)
            print(case.name, tag, 'passed', flush=True)


def boot(binary, fault=False):
    log = subprocess.check_output(['./run.sh', 'incognito=1', binary], text=True, timeout=90)
    if fault:
        assert log.count(': fault:') == 1 and 'bedrock: cell 0: fault: BRK instruction' in log, log
    else:
        assert ': fault:' not in log and 'bedrock: cell 0: exit 0:' in log, log
    return log


def bench():
    for sample in range(11):
        for tag in (('base', 'one') if sample % 2 else ('one', 'base')):
            for app in ('returns', 'bench'):
                log = boot(OUT / f'{app}.{tag}.run')
                lines = [s for s in log.splitlines() if s.startswith(('returns ', 'quic_bench: '))]
                assert len(lines) == (1 if app == 'returns' else 2), log
                print(json.dumps(dict(sample=sample, tag=tag, lines=lines)), flush=True)


if __name__ == '__main__':
    if not __debug__:
        raise SystemExit('Enable Python assertions')
    steps = [arg for arg in sys.argv[1:] if arg != '--large']
    for step in steps or ['prepare', 'prototype', 'collect', 'historical', 'fixtures', 'timings', 'bench', 'execute']:
        if step in ('collect', 'timings', 'fixtures'):
            session({'collect': collect, 'timings': timings, 'fixtures': fixtures}[step])
        else:
            {'prepare': prepare, 'prototype': prototype, 'historical': historical,
             'bench': bench, 'execute': execute}[step]()
