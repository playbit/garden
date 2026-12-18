"""Collect independent N7 inputs and byte-checked flat controls in a disposable compiler tree."""
from pathlib import Path
import shutil
import subprocess
import sys

sys.path.insert(0, 'tests/compiler')
import linker
import test

TOOLS = Path(__file__).resolve().parent
OUT = Path('_build/groups')
SERVICES = ('sys.gateway', 'sys.gpu', 'sys.vault', 'sys.quic', 'sys.fs', 'sys.ap',
            'sys.clipboard', 'sys.replicator')
DESKTOP = ('sketch', 'sys.home', 'sys.ui_gallery', 'tests.color_atlas', 'tests.ui_demo',
           'sys.compositor', *SERVICES)
WORLD = 'tests.world_text'


def edit(name, path, before, after):
    tree = OUT / (name + '.src')
    shutil.copytree('src', tree, dirs_exist_ok=True)
    file = tree / path
    source = file.read_text()
    assert source.count(before) == 1
    file.write_text(source.replace(before, after))
    return tree


def compiler(peer):
    target = (test.BUILD / 'target.bin').read_bytes()
    page = (linker.DIR / 'runtime.bin').read_bytes()

    def objects(name):
        return [Path(path).read_bytes() for path in (linker.DIR / name).read_text().splitlines()]

    sdk = objects('objects')
    files = sdk + [b''] + objects('support')

    def build(label, app, tree='src'):
        print('compile', label, flush=True)
        path = OUT / (label + '.in')
        args = ['--program', tree, app + '.main']
        subprocess.run([test.BUILD / 'export', *args, OUT / 'stock.in'], check=True)
        with path.with_suffix('.ids').open('wb') as out:
            subprocess.run([OUT / 'export', *args, path], stdout=out, check=True)
        assert path.read_bytes() == (OUT / 'stock.in').read_bytes()
        # compare requests both the native flat link and the pre-fixup object.
        # It requires byte equality with LLD and checks the image contract.
        image, table = linker.compare(peer, target, path, files, page)
        obj = (linker.DIR / f'{len(sdk)}.o').read_bytes()
        path.with_suffix('.o').write_bytes(obj)
        path.with_suffix('.bin').write_bytes(image)
        path.with_suffix('.nm').write_text((linker.DIR / 'control.nm').read_text())
        first = path.with_suffix('.ids').read_text().splitlines()[0].split()
        assert image[-132:-100].hex() == first[4], (label, first, image[-132:-100].hex())
        assert table['cell_main'][1] > 0

    return build


def collect(peer, extra=None):
    build = compiler(peer)
    for app in (*DESKTOP, WORLD):
        build(app, app)
    # Shift reach-order IDs with a new app call before the original calls.
    tree = edit('local', 'sketch.g', 'fn main startup std.start.Grants = {',
                'fn announce = print "sketch"\n\nfn main startup std.start.Grants = {\n  announce ()')
    build('local', 'sketch', tree)
    tree = edit('changed', 'std/text/truetype.g', 'if off < 0 || off > data.len - n then return -1',
                'if n <= 0 || off < 0 || off > data.len - n then return -1')
    for app in ('sketch', 'sys.home'):
        build(app + '.changed', app, tree)
    if extra:
        extra(build, tree)
        return
    # Expose shaping roots to this client in isolation. Only the extra
    # group members are priced against the original unmodified app.
    tree = edit('wide', 'tests/world_text.g', '  var dm = try recv boot',
                '  let _ = std.text.shape "EXIT" 0\n  var dm = try recv boot')
    build('wide', WORLD, tree)


def prepare():
    if not __debug__:
        raise SystemExit('Enable Python assertions')
    subprocess.run(linker.MAKE + ['-f', TOOLS / 'study.mk', f'study_tools={TOOLS}',
                                 'linker-input', test.BUILD / 'target.bin', test.BUILD / 'export',
                                 OUT / 'export'], check=True)


def run(extra=None):
    prepare()
    test.session(lambda peer: collect(peer, extra), batch=True)


if __name__ == '__main__':
    run()
