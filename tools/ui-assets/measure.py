"""Run after gmake in each checkout. Compare stock G-to-C and N7 links and run both."""
from hashlib import sha256
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys

sys.path.insert(0, 'tools/executable-pages/data')
from check import slots
from collect import DESKTOP, SOLO

sys.path.insert(0, 'tests/compiler')
import linker
import test

sys.path.insert(0, 'tools/prepared-study')
from portable import assets_from, rebuild
sys.path.insert(0, 'tools')
from blobid import blob_id

if not __debug__:
    raise SystemExit("Enable assertions")

OUT = Path('_build/ui-data')
CHECKS = ('tests.text', 'tests.ui_assets', 'tables', 'atlas')


def collect(peer):
    def objects(name):
        return [Path(p).read_bytes() for p in (linker.DIR / name).read_text().splitlines()]

    files = objects('objects') + [b''] + objects('support')
    target = (test.BUILD / 'target.bin').read_bytes()
    page = (linker.DIR / 'runtime.bin').read_bytes()
    built = {app: Path(path + '.bin') for path, app in re.findall(
        r'^_build/obj/(.*)\.c\.stamp: private G_MAIN := (.*)\.main$', Path('_build/programs.mk').read_text(), re.M)}
    for app in (*DESKTOP, SOLO[0], *CHECKS):
        path = OUT / (app + '.in')
        tree = OUT / 'src' if app in ('tables', 'atlas') else Path('src')
        subprocess.run([test.BUILD / 'export', '--program', tree, app + '.main', path], check=True)
        image, _ = linker.compare(peer, target, path, files, page)
        (OUT / 'native' / (app + '.bin')).write_bytes(image)
        if tree == Path('src'):
            binary = Path('_build') / built[app]
        else:
            with (OUT / 'probe.c').open('wb') as out:
                subprocess.run(['_build/lang', 'build', tree, app + '.main'], stdout=out, check=True)
            subprocess.run(['_build/app-backend', '--direct', '_build/app.env', OUT / 'probe.c', OUT], check=True)
            binary = OUT / 'app.bin'
        other = binary.read_bytes()
        (OUT / 'c' / (app + '.bin')).write_bytes(other)
        assert slots(image) == slots(other), app
        print(app, path.stat().st_size, len(other), len(image), len(slots(image)), flush=True)


def account():
    catalog = Path('_build/system-assets').read_bytes()
    assets = assets_from(catalog)
    sizes = {k: len(data) for k, (_, data) in assets.items()}
    print('checkout catalog', len(assets), len(catalog))
    for name in ('initramfs.cpio', 'loader.cpio'):
        print(name, (Path('_build') / name).stat().st_size)
    if Path('src/std/ui/icons.bin').exists():
        tables = Path('src/std/text/unicode')
        ink = blob_id(Path('src/std/ui/icons.bin').read_bytes())
        ranges = blob_id((tables / 'ranges.bin').read_bytes())
        text = {blob_id(p.read_bytes()) for p in tables.glob('*.bin')}
        generated = text | {ink}
        assert len(generated) == 6 and generated <= assets.keys()
        for name, expected in [('atlas', {ink}), ('tables', text), ('sys.compositor', {ranges}),
                               ('tests.text', {ranges}), ('sketch', generated), ('sys.home', generated),
                               ('tests.world_text', set()), ('sys.gpu', set())]:
            keys = slots((OUT / 'native' / (name + '.bin')).read_bytes())
            assert generated.intersection(keys) == expected, name
    for apps in DESKTOP, SOLO:
        print('population', apps[0], 'checked', sum((OUT / (a + '.in')).stat().st_size for a in apps))
        for mode in ('c', 'native'):
            images = [(OUT / mode / (a + '.bin')).read_bytes() for a in apps]
            keys = set(k for image in images for k in slots(image))
            packed = rebuild(sorted(keys), assets)
            selected = len(packed)
            if apps == SOLO:
                assert len(keys) == 2
                dedicated(mode, packed)
            copies = [16 + sum(sizes[key] + 40 for key in slots(b)) for b in images if slots(b)]
            print(mode, 'files', sum(map(len, images)), 'slots', sum(len(slots(b)) for b in images),
                  'union', len(keys), selected, 'copies', sum(copies))
            for unit in (4096, 65536):
                def rounded(n):
                    u = 2097152 if unit == 65536 and n >= 2097152 else unit
                    return (n + u - 1) // u * u
                print(unit, 'files', sum(rounded(len(b)) for b in images), 'selected', rounded(selected),
                      'copies', sum(map(rounded, copies)))


def dedicated(mode, packed):
    # Only the two application binaries, init, Bedrock and their public blobs.
    catalog = OUT / 'catalog'
    catalog.write_bytes(packed)
    rows = [row for row in Path('_build/loader.list').read_text().splitlines()
            if row.startswith(('dir /dev ', 'nod /dev/console ', 'dir /proc ', 'file /cell ', 'file /init '))]
    rows += ['dir /garden 0755 0 0', 'dir /garden/_build 0755 0 0', 'dir /garden/_build/apps 0755 0 0',
             'file /garden/_build/apps/init.bin _build/apps/init.bin 0644 0 0',
             f'file /system-assets {catalog} 0444 0 0']
    for app in SOLO:
        rows.append(f'file /garden/{app}.bin {OUT}/{mode}/{app}.bin 0644 0 0')
    listing = OUT / 'dedicated.list'
    listing.write_text('\n'.join(rows) + '\n')
    archive = OUT / mode / 'dedicated.cpio'
    with archive.open('wb') as out:
        subprocess.run(['_build/linux/gen_init_cpio', listing], check=True, stdout=out)
    cmd = ('console=hvc0 driver_async_probe=virtio-pci compositor=0 gpu=1 first=2'
           ' -- /garden/tests.world_text.bin /garden/sys.gpu.bin /garden/_build/apps/init.bin')
    log = subprocess.check_output(['_build/vzrun', '_build/linux/Image', archive, cmd,
                                   '2048', '4', 'gpu=1', 'disk=_build/store.img', 'incognito=1'],
                                  stderr=subprocess.STDOUT, text=True, timeout=90)
    assert 'mask, occlusion and perspective passed' in log and ': fault:' not in log, log[-1800:]
    print(mode, 'dedicated archive', archive.stat().st_size)


def run(mode):
    def boot(*apps, options=()):
        cmd = ['./run.sh', 'incognito=1', *options, *(OUT / mode / (a + '.bin') for a in apps)]
        p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=90)
        assert p.returncode == (3 if options else 0) and ': fault:' not in p.stdout, p.stdout[-2000:]
        if not options:
            assert 'cell 0: exit 0:' in p.stdout, p.stdout[-2000:]
        return p.stdout

    results = []
    for app in ('tables', 'atlas'):
        results.append(re.search(app + r' ([0-9a-f]{64})', boot(app))[1])
        print(mode, app, results[-1])
    log = OUT / mode / 'shapes.txt'
    log.write_text(boot('tests.text'))
    subprocess.run([sys.executable, 'tests/text_shape.py', log], check=True, stdout=subprocess.DEVNULL)
    s = boot('sys.compositor', 'tests.ui_assets', 'sys.gpu',
             options=('compositor=0', 'gpu=2', 'frames=5', 'timeout=12'))
    assert 'ui_assets: on screen' in s and 'ui_assets: clipped outline' in s, s[-2000:]
    frame = Path('_build/frames/5.png').read_bytes()
    (OUT / mode / 'icons.png').write_bytes(frame)
    print(mode, 'frame', sha256(frame).hexdigest())
    return results, frame


if __name__ == '__main__':
    subprocess.run(linker.MAKE + ['linker-input', test.BUILD / 'target.bin', test.BUILD / 'export'], check=True)
    for mode in ('c', 'native'):
        (OUT / mode).mkdir(exist_ok=True, parents=True)
    tree = shutil.copytree('src', OUT / 'src', dirs_exist_ok=True)
    shutil.copy('tools/executable-pages/data/tables.g', tree)
    shutil.copy(Path(__file__).with_name('atlas.g'), tree)
    test.session(collect, batch=True)
    account()
    baseline = run('c')
    assert run('native') == baseline
