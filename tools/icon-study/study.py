"""From the repository root after gmake, run python3 -B tools/icon-study/study.py SVG_DIRECTORY."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import hashlib
import json
import statistics
import shutil
import struct
import subprocess
import sys

from PIL import Image, ImageChops
from paths import read, raster

sys.path.insert(0, 'tools')
from blobid import base58, blob_id
sys.path.insert(0, 'tools/prepared-study')
from portable import assets_from, rebuild
sys.path.insert(0, 'tools/executable-pages/data')
from check import slots
import linker
import test

HERE = Path(__file__).parent
OUT = Path('_build/art')
SRC = OUT / 'src'
PROBE = SRC / 'tests/art.g'
ASSETS = assets_from(Path('_build/system-assets').read_bytes())


workers = ThreadPoolExecutor(max_workers=5)
jobs = []


def build(name, main='tests.art.main'):
    dest = OUT / name
    dest.mkdir(exist_ok=True)
    with (dest / 'app.c').open('wb') as f:
        subprocess.run(['_build/lang', 'build', SRC, main], check=True, stdout=f)
    if name in ('float', 'compact'):
        link(dest)
    else:
        jobs.append(workers.submit(link, dest))


def link(dest):
    subprocess.run(['_build/app-backend', '--direct', '_build/app.env', dest / 'app.c', dest], check=True)


def blob(data):
    key = blob_id(data)
    ASSETS[key] = len(data), data
    return f'const DATA str = blob "{base58(key)}"\n'


def catalog():
    (OUT / 'assets').write_bytes(rebuild(ASSETS, ASSETS))
    listing = Path('_build/loader.list').read_text().replace('_build/system-assets', str(OUT / 'assets'))
    (OUT / 'boot.list').write_text(listing)
    with (OUT / 'boot.cpio').open('wb') as f:
        subprocess.run(['_build/linux/gen_init_cpio', OUT / 'boot.list'], stdout=f, check=True)


def boot(name, scale=0, capture=False, binary='app.bin'):
    opts = ['incognito=1', 'disk=_build/store.img', f'share={Path.cwd()}']
    cmd = 'console=hvc0 share=garden driver_async_probe=virtio-pci '
    if scale:
        opts += ['gpu=1']
        cmd += (f'compositor=0 gpu=2 frames={10 if capture else 0} first=3 -- '
                f'/garden/{OUT}/d{scale}/app.bin /garden/{OUT}/{name}/{binary} /garden/_build/apps/gpu.g.bin')
    else:
        cmd += f'first=1 -- /garden/{OUT}/{name}/app.bin'
    cmd += ' /garden/_build/apps/init.bin'
    p = subprocess.run(['_build/vzrun', '_build/linux/Image', OUT / 'boot.cpio', cmd, '2048', '4', *opts],
                       timeout=40, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    (OUT / name / f'{scale}.log').write_text(p.stdout)
    assert ': fault:' not in p.stdout and p.returncode == 0, p.stdout[-1800:]
    return p.stdout


def export(shapes, control):
    name = 'float' if control else 'compact'
    code = (HERE / 'compact.g').read_text()
    if control:
        code = 'fn point pos ref int -> std.outline.Point = {\n  pos = copy pos + 8\n  std.outline.Point { load f32 DATA (copy pos - 8), load f32 DATA (copy pos - 4) }\n}\n\n' + code[code.index('fn prepare'):]
    source = Path('src/tests/blobs.g').read_text()
    printer = source[source.index('fn hex bytes'):source.index('fn report label')]
    data = b''.join(shapes.values())
    PROBE.write_text(blob(data) + code + printer + (HERE / 'export.g').read_text())
    build(name)
    catalog()
    log = boot(name)
    assert 'cell 0: exit 0:' in log, log[-1200:]
    records = []
    for line in log.splitlines():
        if line.startswith('record '):
            records.append(bytearray.fromhex(line[7:]))
        if line.startswith('words '):
            records[-1].extend(bytes.fromhex(line[6:]))
    result = dict(zip(shapes, records, strict=True))
    assert all(struct.unpack_from('<I', b)[0] == len(b)-20 for b in records)
    words = b''.join(b[20:] for b in records)
    print(name, 'row padded', sum((len(b) - 20 + 1023) // 1024 * 1024 for b in records))
    digest = hashlib.sha256(words).hexdigest()
    if control:
        assert digest == '3ba92da4a977691be6fd9180cf01e9a206ad33d642bd3fee8918130db42f8d0f'
    print(name, 'commands', len(data), 'words in bytes', len(words), digest)
    return result


def edit(path, *changes):
    text = Path('src', path).read_text()
    for old, new in changes:
        assert text.count(old) == 1, old
        text = text.replace(old, new)
    (SRC / path).write_text(text)


def desktop(scale):
    # Accumulate guest CPU counter intervals. Avoid a console write per asset.
    edit('sys/desktop.g', ('  gpu.start g s', f'  gpu.start g s\n  halves = {scale}\n  layout ()'))
    edit('std/scene/host.g',
         ('  print "compositor: cell " clients[k].cell " resource " (hex16 r.hash)', '  let start = cpuTicks ()'),
         ('  let took = us a.ticks', '''  store.admission = store.admission + cpuTicks () - start
  store.hashing = store.hashing + a.ticks
  let took = us a.ticks'''),
         ('          let n = int r.size', '          let before = cpuTicks ()\n          let n = int r.size'),
         ('              hold c k r { mem = snapshot', '''              store.snapshot = store.snapshot + cpuTicks () - before
              hold c k r { mem = snapshot'''),
         ('''  if r.kind == u32 ImageResource then print ": an image " else print ": an outline "
  print r.w "x" r.h ", hashed in " took " us\\n"''', ''))
    edit('std/scene/store.g',
         ('fn sync g ref', '''global admission int
global hashing int
global snapshot int
global upload int
global traffic int
global pictures int

fn ns ticks int -> int = ticks * 1000000000 / cpuHz ()

fn sync g ref'''),
         ('        images[p] = Image { made = true', '        let before = cpuTicks ()\n        images[p] = Image { made = true'),
         ('        if resources[i].r.format != FORMAT_RGBA16F', '''        upload = upload + cpuTicks () - before
        pictures = pictures + 1
        traffic = traffic + int resources[i].r.size
        if resources[i].r.format != FORMAT_RGBA16F'''),
         ('  for p in 0..SCENES * TEXTURES {\n    if shownretired', '''  if traffic > 0 then {
    print "host " pictures " " traffic " " (ns snapshot) " " (ns admission) " " (ns hashing) " " (ns upload) "\\n"
    traffic = 0
  }
  for p in 0..SCENES * TEXTURES {
    if shownretired'''))
    build(f'd{scale}', 'sys.compositor.main')


def client(name, data, ids=None):
    declaration = blob(data)
    code = (HERE / 'client.g').read_text()
    if ids is None:
        code += declaration + (HERE / ('compact.g' if name == 'A' else 'prepared.g')).read_text()
        code += (HERE / 'vector.g').read_text()
        edit('std/ui.g', ('global assets buffer 1 Asset', 'global assets buffer 36 Asset'),
             ('    let _ = sendresource (clone w.out)',
              '''    if i > 0 && i % 12 == 0 then {
      let start = cpuTicks ()
      flush w
      tests.art.blocked = tests.art.blocked + cpuTicks () - start
    }
    let _ = sendresource (clone w.out)'''),
             ('    let n = scene.Node { kind = scene.Outline, parent = parent, x = f32 x, y = f32 y, w = f32 els[i].w, h = f32 els[i].h,',
              '''    let b = tests.art.shapes[els[i].srcx].bounds
    let s = f32 els[i].w / 16
    let n = scene.Node { kind = scene.Outline, parent = parent, x = f32 x + s * b.x, y = f32 y + s * b.y, w = s * b.w, h = s * b.h,'''))
    else:
        edit('std/ui.g')
        edit('std/ui/icons.g',
             ('const ROWS int = 5', 'const ROWS int = ' + ('5' if name == 'stock' else '3')),
             (base58(blob_id(Path('src/std/ui/icons.bin').read_bytes())), base58(blob_id(data))),
             ('  atlas px', '''  let t = cpuTicks ()
  atlas px
  let h = cpuTicks ()
  tests.art.work = h - t'''),
             ('  let r = scene.Resource', '  tests.art.hashes = cpuTicks () - h\n  let r = scene.Resource'))
        code += 'const IDS str = ' + json.dumps(''.join(chr(i + 48) for i in ids)) + '\n'
        code += '''fn draw i int, size int, color u64 = {
  std.ui.sizedicon (try decode std.ui.icons.Icon (encode (u32 (int IDS[i] - 48)))) (color == WHITE) size
}
'''
    PROBE.write_text(code)
    (OUT / (name + '.bin')).write_bytes(data)
    print(name, 'payload', len(data), 'declaration', len(declaration))
    build(name)
    if name != 'F':
        subprocess.run([test.BUILD / 'export', '--program', SRC, 'tests.art.main', OUT / name / 'program.in'], check=True)


def native(peer):
    def objects(name):
        return [Path(p).read_bytes() for p in (linker.DIR / name).read_text().splitlines()]

    files = objects('objects') + [b''] + objects('support')
    target = (test.BUILD / 'target.bin').read_bytes()
    page = (linker.DIR / 'runtime.bin').read_bytes()
    for name in ('stock', 'R', 'A', 'B'):
        dest = OUT / name
        image, _ = linker.compare(peer, target, dest / 'program.in', files, page)
        (dest / 'native.bin').write_bytes(image)
        other = (dest / 'app.bin').read_bytes()
        keys = slots(other)
        assert keys == slots(image) and blob_id((OUT / (name + '.bin')).read_bytes()) in keys
        print(name, 'C', len(other), 'N7', len(image), 'slots', len(keys), 'catalog', len(rebuild(keys, ASSETS)))


def report(name, scale, capture, binary='app.bin'):
    vector = name in ('A', 'B', 'F')
    frames = Path('_build/frames')
    frames.mkdir(exist_ok=True)
    log = boot(name, scale, capture, binary)
    assert 'cell 1: exit 0:' in log and 'finished' in log and '; 0 refusals,' in log, log[-2000:]
    clients = [list(map(int, l.split()[1:])) for l in log.splitlines() if l.startswith('client ')]
    hosts = [list(map(int, l.split()[1:])) for l in log.splitlines() if l.startswith('host ')]
    assert [s[1] for s in clients] == [0, 36 if vector else 1, 0]
    assert hosts[-1][0] == clients[1][1] and len(hosts) == (3 if vector else 1)
    sent = sum(h[1] for h in hosts)
    times = [*clients[1][2:], clients[2][4], *hosts[-1][2:]]
    print('capture' if capture else 'run', name, scale, binary, sent, *times, flush=True)
    if capture:
        # The second and third completed client frames must show the same pixels.
        paths = []
        for i in [1, 2]:
            frame = log.split(f'client {i} ')[0].rsplit('bedrock: frame ', 1)[1].split(':')[0]
            paths.append(frames / f'{int(frame)}.png')
        assert paths[0] != paths[1] and paths[0].read_bytes() == paths[1].read_bytes()
        dest = OUT / name / f'{scale}.png'
        if binary == 'native.bin':
            assert paths[1].read_bytes() == dest.read_bytes()
        else:
            shutil.copyfile(paths[1], dest)
    return times


def pictures():
    for scale in (2, 3, 4, 8):
        for name in ('stock', 'R', 'A', 'B', 'F'):
            report(name, scale, True)
        assert (OUT / 'A' / f'{scale}.png').read_bytes() == (OUT / 'B' / f'{scale}.png').read_bytes()
        pixels(scale)
    for name in ('stock', 'R', 'A', 'B'):
        report(name, 3, True, 'native.bin')


def pixels(scale):
    images = {n: Image.open(OUT / n / f'{scale}.png').convert('RGB') for n in ('stock', 'R', 'A', 'F')}
    for x, y in [('stock', 'R'), ('A', 'F')]:
        d = ImageChops.difference(images[x], images[y])
        changed = sum(count for count, color in d.getcolors(d.width*d.height) if color != (0, 0, 0))
        print(scale, x, y, 'different pixels', changed, 'max', max(hi for lo, hi in d.getextrema()))
    # Black icons on white. Count red samples below 128 in each design box.
    for name in ('stock', 'A'):
        counts = []
        for i in range(36):
            x = (8 + i % 12 * 24) * scale // 2
            y = (8 + i // 12 * 20) * scale // 2
            tile = images[name].crop((x, y, x + 8*scale, y + 8*scale))
            counts.append(sum(tile.getchannel('R').histogram()[:128]))
        print(name, 'dark samples', sum(counts), counts)


def timings(binary):
    names = ['stock', 'R', 'A', 'B']
    results = {name: [] for name in names}
    for n in range(7):
        for name in names[n % 4:] + names[:n % 4]:
            results[name].append(report(name, 2, False, binary))
    print('microseconds, median (min-max): work hash submit ack flush repeat snapshot admit verify upload')
    for name, rows in results.items():
        print(name, *(f'{statistics.median(v)/1000:.1f} ({min(v)/1000:.1f}-{max(v)/1000:.1f})'
                      for v in zip(*rows)))


def study(folder):
    if not __debug__:
        raise SystemExit('Enable assertions')
    subprocess.run(linker.MAKE + ['linker-input', test.BUILD / 'target.bin', test.BUILD / 'export'], check=True)
    stock, common, small, shapes = read(folder)
    shutil.copytree('src', SRC, dirs_exist_ok=True)
    control = export(shapes, True)
    prepared = export(small, False)
    print('max bounds delta', max(abs(a-b) for k in small
                                  for a, b in zip(struct.unpack_from('<4f', control[k], 4),
                                                  struct.unpack_from('<4f', prepared[k], 4))))
    client('stock', Path('src/std/ui/icons.bin').read_bytes(), [stock.index(k) for k in common])
    client('R', raster(stock, common), range(36))
    for name, records in [('A', small), ('B', prepared), ('F', control)]:
        client(name, b''.join(records[k] for k in common))
    for scale in (2, 3, 4, 8):
        desktop(scale)
    catalog()
    for job in jobs:
        job.result()
    test.session(native, batch=True)
    pictures()
    timings('app.bin')
    timings('native.bin')


if __name__ == '__main__':
    study(Path(sys.argv[1]))
