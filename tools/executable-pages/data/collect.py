"""Run after gmake full. Only a copy of the compiler fixture gets the experimental layout."""
from contextlib import chdir
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import time

if not __debug__:
    raise SystemExit('Enable Python assertions')

from assets import generate

sys.path.insert(0, 'tests/compiler')
import linker
import test

HERE = Path(__file__).resolve().parent
OUT = Path('_build/immutable')
VM = OUT / 'garden'
SERVICES = ('sys.gateway', 'sys.gpu', 'sys.vault', 'sys.quic', 'sys.fs', 'sys.ap',
            'sys.clipboard', 'sys.replicator')
FOUR = ('sketch', 'sys.home', 'sys.ui_gallery', 'tests.ui_demo')
DESKTOP = (*FOUR, 'tests.color_atlas', 'sys.compositor', *SERVICES)
SOLO = ('tests.world_text', 'sys.gpu')
CASES = (*DESKTOP, SOLO[0], 'tests.text', 'tests.ui_assets', 'local', 'wide', 'icon', 'edited', 'tables', 'spaces')
SPACES = struct.pack('<4I65s3x', 2, 1, 3, 1, b'shared')
MODES = ('flat', 'order', 'blob')


def copy(name, src='src'):
    return Path(shutil.copytree(src, OUT / name, dirs_exist_ok=True))


def prepare():
    subprocess.run(linker.MAKE + ['linker-input', test.BUILD / 'target.bin', test.BUILD / 'export'], check=True)
    compiler = copy('compiler')
    subprocess.run(['patch', '-s', '-p1', '-i', HERE / 'order.patch'], cwd=compiler, check=True)
    build = VM / '_build'
    for name in ('linux/Image', 'initramfs.cpio', 'vzrun', 'store.img', 'apps/init.bin', 'garden'):
        dest = build / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.unlink(missing_ok=True)
        source = Path('_build') / name
        if name in ('vzrun', 'garden'):
            dest.symlink_to(source.resolve())
        else:
            dest.hardlink_to(source)
    shutil.copy('run.sh', VM)
    tmp = OUT / 'backend'
    tmp.mkdir(exist_ok=True)
    with (tmp / 'compiler.g.c').open('w') as out:
        subprocess.run(['_build/lang', 'build', compiler, 'tests.compiler.main', tmp / 'app.deps'],
                       stdout=out, check=True)
    subprocess.run(['_build/app-backend', '--direct', '_build/app.env', tmp / 'compiler.g.c', tmp], check=True)
    (build / 'tests').mkdir(exist_ok=True)
    shutil.copy(tmp / 'app.bin', build / 'tests/compiler.g.bin')

    inputs()


def inputs():
    blobs = generate(copy('blobs'))
    icons = copy('icons') / 'std/ui/icons.g'
    icons.write_text(re.sub(r'icon px 0 "[^"]+"', 'icon px 0 "p4096"', icons.read_text()))
    changed = generate(copy('revision', OUT / 'icons'))
    assert len(blobs.keys() & changed.keys()) == 5
    for name, tree in [('src', 'src'), ('blobs', OUT / 'blobs')]:
        sketch = copy('local-' + name, tree) / 'sketch.g'
        main = 'fn main startup std.start.Grants = {'
        s = sketch.read_text()
        assert s.count(main) == 1
        sketch.write_text(s.replace(main, main + '\n  print "local sketch revision\\n"'))
        wide = copy('wide-' + name, sketch.parent) / 'sketch.g'
        wide.write_text(wide.read_text().replace('local sketch revision', 'x' * 17000))
    for name, entries in [('blob', blobs), ('both', blobs | changed)]:
        for key, data in entries.items():
            (OUT / key.hex()).write_bytes(data)
        original = Path('_build/system-assets').read_bytes()
        count, = struct.unpack_from('<Q', original, 8)
        assert count + len(entries) <= 60
        cut = 16 + 40 * count
        catalog = (struct.pack('<8sQ', b'GRNSYS3', count + len(entries)) + original[16:cut]
                   + b''.join(struct.pack('<Q32s', len(b), k) for k, b in entries.items())
                   + original[cut:] + b''.join(entries.values()))
        (OUT / name).write_bytes(catalog)
        print('catalog', name, len(original), len(catalog))
    for name in ('flat', 'order', 'assets'):
        (OUT / name).mkdir(exist_ok=True)


def export(label, blob):
    name = 'blobs' if blob else 'src'
    tree = OUT / name if blob else Path('src')
    app = label
    if label in ('local', 'wide'):
        tree, app = OUT / (label + '-' + name), 'sketch'
    if label in ('icon', 'edited'):
        tree = OUT / ('revision' if blob else 'icons')
        app = 'sketch' if label == 'icon' else 'tests.ui_assets'
    if label == 'tables':
        tree = copy('tables-' + name, tree)
        shutil.copy(HERE / 'tables.g', tree)
    if label == 'spaces':
        tree = copy('spaces-' + name, tree)
        (tree / 'spaces.g').write_text('persist count int in shared\n\n'
                                       'fn main = print (std.text.unicode.properties (u32 count)) "\\n"\n')
    path = OUT / ('assets' if blob else 'flat') / (label + '.in')
    start = time.perf_counter()
    subprocess.run([test.BUILD / 'export', '--program', tree, app + '.main', path], check=True)
    return path, (time.perf_counter() - start) * 1000


def collect(stock, ordered):
    def objects(name):
        return [Path(p).read_bytes() for p in (linker.DIR / name).read_text().splitlines()]

    sdk = objects('objects')
    files = sdk + [b''] + objects('support')
    bundle = linker.bundle(files)
    target = (test.BUILD / 'target.bin').read_bytes()
    page = (linker.DIR / 'runtime.bin').read_bytes()
    for label in CASES:
        print('link', label, flush=True)
        for blob in (False, True):
            path, _ = export(label, blob)
            image, table = linker.compare(stock, target, path, files, page)
            path.with_suffix('.bin').write_bytes(image)
            shutil.copy(linker.DIR / f'{len(sdk)}.o', path.with_suffix('.o'))
            path.with_suffix('.start').write_text(str(table['cell_main'][0] - linker.BASE))
            if not blob:
                result = linker.link(ordered, target, path.read_bytes(), bundle, page, writer=image[4] & 1)
                (OUT / 'order' / (label + '.bin')).write_bytes(result)
    # A caller can also supply a declaration separately from the checked stream.
    source = (OUT / 'flat/tables.in').read_bytes()
    original = (OUT / 'order/tables.bin').read_bytes()
    supplied = linker.link(ordered, target, source, bundle, page, spaces=SPACES)
    pos = (struct.unpack_from('<I', supplied, 4)[0] & ~3) - linker.BASE
    assert pos >= 64 and supplied[pos:pos + len(SPACES)] == SPACES
    end, = struct.unpack_from('<Q', original, 56)
    stop, = struct.unpack_from('<Q', supplied, 56)
    assert supplied[stop-4096:stop] == original[end-4096:end]
    for label in ('sketch', 'sys.home'):
        for n in range(6):
            for i in range(3):
                mode = MODES[(n + i) % 3]
                path, ms = export(label, mode == 'blob')
                data = path.read_bytes()
                image = (OUT / ('order' if mode == 'order' else path.parent.name) / (label + '.bin')).read_bytes()
                start = time.perf_counter()
                result = linker.link(ordered if mode == 'order' else stock, target, data, bundle, page,
                                     writer=image[4] & 1)
                elapsed = (time.perf_counter() - start) * 1000
                assert result == image
                print('timing', label, mode, n, round(ms, 2), round(elapsed, 2), flush=True)


def experiment(stock):
    root = Path.cwd()
    def run(ordered):
        with chdir(root):
            collect(stock, ordered)
    with chdir(VM):
        log = test.session(run, batch=True)
    (OUT / 'padding').write_bytes(log)


if __name__ == '__main__':
    prepare()
    test.session(experiment, batch=True)
