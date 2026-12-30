"""Run from the Garden root after gmake full. Use a disposable worktree."""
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
import hello

OUT = Path('_build/size')
APPS = ('tests.hello', 'sys.quic', 'sketch', 'sys.home', 'sys.gateway', 'sys.gpu',
        'sys.vault', 'sys.compositor', 'tests.compiler.printers')
TIMED = APPS[:4]
linker.MAKE += ['-f', HERE / 'study.mk']


def prepare():
    OUT.mkdir(exist_ok=True)
    suite.OUT.mkdir(parents=True, exist_ok=True)
    groups = HERE.parent / 'groups'
    subprocess.run(linker.MAKE + ['-f', groups / 'study.mk', f'study_tools={groups}',
                                  'linker-input', test.BUILD / 'target.bin', test.BUILD / 'export',
                                  '_build/groups/export'], check=True)
    for app in APPS:
        args = ['src', app + '.main']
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

    # Compare with the last unmodified emitter on the same source tree.
    tree = OUT / 'src'
    shutil.copytree('src', tree, dirs_exist_ok=True)
    path = tree / 'sys/compiler/arm64.g'
    path.write_bytes(subprocess.check_output(['git', 'show', '89ae5903:src/sys/compiler/arm64.g']))
    subprocess.run(linker.MAKE + [OUT / 'compiler.bin'], check=True)


def session(action):
    # Keep the test driver's boot, channel, shutdown and fault checks.
    driver = Path(test.__file__).read_text()
    old = '/garden/_build/tests/compiler.g.bin'
    assert driver.count(old) == 1
    path = OUT / 'baseline.py'
    path.write_text(driver.replace(old, '/garden/_build/size/compiler.bin'))
    baseline = runpy.run_path(str(path))['session']
    baseline(lambda a: test.session(lambda b: action([a, b]), batch=True), batch=True)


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


def timings(peers):
    target = (test.BUILD / 'target.bin').read_bytes()
    page = (linker.DIR / 'runtime.bin').read_bytes()
    # Same object order as linker.compare, including the generated object slot.
    bundle = linker.bundle(objects('objects') + [b''] + objects('support'))
    for sample in range(21):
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
    for sample in range(21):
        for tag in (('base', 'one') if sample % 2 else ('one', 'base')):
            log = boot(OUT / f'tests.hello.{tag}.bin')
            match = hello.HELLO.search(log)
            assert match, log
            print(json.dumps(dict(sample=sample, tag=tag, sync=int(match[3]), batch=int(match[6]))))
            for app in ('returns', 'bench'):
                log = boot(OUT / f'{app}.{tag}.run')
                lines = [s for s in log.splitlines() if s.startswith(('returns ', 'quic_bench: '))]
                assert len(lines) == (1 if app == 'returns' else 2), log
                print(json.dumps(dict(sample=sample, tag=tag, lines=lines)), flush=True)


if __name__ == '__main__':
    if not __debug__:
        raise SystemExit('Enable Python assertions')
    for step in sys.argv[1:] or ['prepare', 'collect', 'fixtures', 'timings', 'bench']:
        if step in ('collect', 'timings', 'fixtures'):
            session({'collect': collect, 'timings': timings, 'fixtures': fixtures}[step])
        else:
            {'prepare': prepare, 'bench': bench}[step]()
