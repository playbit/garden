"""Exercise the actual images on disposable disks. Keep captures under the private share."""
from hashlib import sha256
from pathlib import Path
import re
import shutil
import subprocess

from collect import OUT, VM, MODES
from check import slots


def catalog(name):
    # The original is a hard link. Replace only the private directory entry.
    dest = VM / '_build/initramfs.cpio'
    dest.unlink(missing_ok=True)
    if not name:
        dest.hardlink_to('_build/initramfs.cpio')
        return
    listing = Path('_build/initramfs.list').read_text()
    assert listing.count('file /system-assets _build/system-assets ') == 1
    listing = listing.replace('file /system-assets _build/system-assets ', f'file /system-assets {OUT / name} ')
    (OUT / 'list').write_text(listing)
    with dest.open('wb') as out:
        subprocess.run(['_build/linux/gen_init_cpio', OUT / 'list'], stdout=out, check=True)
    print(name, 'archive', dest.stat().st_size)


def boot(*args, live=False):
    r = subprocess.run(['./run.sh', 'incognito=1', *args], cwd=VM,
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=100)
    log = r.stdout
    assert r.returncode == (3 if live else 0) and ': fault:' not in log and 'panic:' not in log, log[-2000:]
    assert ('guest is still running' if live else 'cell 0: exit 0:') in log, log[-2000:]
    return log


def trial(mode):
    base = OUT / ('assets' if mode == 'blob' else mode)
    for name in ('sys.compositor', 'sys.gpu', 'tables', 'tests.text', 'tests.ui_demo',
                 'tests.ui_assets', 'edited', 'tests.world_text'):
        shutil.copy(base / (name + '.bin'), VM)
    digest = re.search(r'tables ([0-9a-f]{64})', boot('tables.bin'))[1]
    print(mode, 'Unicode', digest)
    log = boot('tests.text.bin')
    shapes = re.findall(r'^shape .*', log, re.M)
    assert len(shapes) == 42 and 'ink-bearing outlines' in log and 'composite, implied point' in log, log[-2000:]
    print(mode, 'shapes', len(shapes), sha256(str(shapes).encode()).hexdigest())
    assert 'mask, occlusion and perspective passed' in boot('compositor=0', 'gpu=1',
                                                          'tests.world_text.bin', 'sys.gpu.bin')
    # Avoid dumping the 21 benchmark frames. Use the static grid for pixels.
    log = boot('compositor=0', 'gpu=2', 'timeout=8', 'sys.compositor.bin', 'tests.ui_demo.bin',
               'sys.gpu.bin', live=True)
    assert 'ui_demo: on screen' in log, log[-2000:]
    for label, n in (('the same', 0), ('one changed', 1)):
        assert re.search(f'ui_demo: 2000 elements, {label}, mean of 10: .* {n} records;', log), log[-2000:]
    frames = []
    for app in ('tests.ui_assets', 'edited'):
        log = boot('compositor=0', 'gpu=2', 'frames=5', 'timeout=6',
                   'sys.compositor.bin', app + '.bin', 'sys.gpu.bin', live=True)
        assert 'ui_assets: on screen' in log and 'ui_assets: clipped outline' in log, log[-2000:]
        path = VM / '_build/frames/5.png'
        shutil.copy(path, OUT / f'{mode}-{app}.png')
        frames.append(path.read_bytes())
        print(mode, app, path.name, sha256(frames[-1]).hexdigest())
    assert frames[0] != frames[1]
    return digest, shapes, frames


def probe(name):
    # Time the stock first mapping and slot resolution on a fresh cell,
    # without depending on UI scheduling or running modified app code.
    ids = slots((OUT / name / 'sketch.bin').read_bytes())
    src = OUT / 'probe.c'
    src.write_text('#include "cell/cell.h"\n#define COUNT ' + str(len(ids)) + '''
__asm__(".globl cell_binary_flags\\n.set cell_binary_flags, 2\\n");
static const struct {
    struct sys_asset_slot slots[COUNT];
    struct sys_asset_footer footer;
} manifest __attribute__((used, section(".garden.assets"))) = {{
''' + ''.join('{{' + ','.join(map(str, key)) + '}},\n' for key in ids) + '''
}, {SYS_ASSET_MAGIC, COUNT, 0}};
void cell_main(const struct sys_boot_info* boot) {
    static const uint8_t* bytes[COUNT];
    static uint64_t lengths[COUNT];
    uint64_t start = cell_ticks();
    cell_blobs(boot->assets, manifest.slots, COUNT, bytes, lengths);
    uint64_t n = (cell_ticks() - start) * 1000000000 / cell_ticks_per_second();
    char line[] = "map ns 0000000000\\n";
    for (int i = 16; i >= 7; --i, n /= 10)
        line[i] = (char)('0' + n % 10);
    cell_write(line, sizeof line - 1);
    cell_exit(0);
}
''')
    subprocess.run(['_build/app-backend', '--direct', '_build/app.env', src, OUT], check=True)
    shutil.copy(OUT / 'app.bin', VM / (name + '.bin'))


if __name__ == '__main__':
    catalog(None)
    reference = trial('flat')
    assert trial('order') == reference
    catalog('both')
    assert trial('blob') == reference
    for name in ('flat', 'assets'):
        probe(name)
    for n in range(6):
        for name in (('flat', 'assets') if n % 2 == 0 else ('assets', 'flat')):
            catalog('blob' if name == 'assets' else None)
            log = boot(name + '.bin')
            print('map', n, name, int(re.search(r'map ns (\d+)', log)[1]))
