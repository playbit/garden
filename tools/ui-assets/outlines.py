"""Generate one outline collection from an explicitly ordered set of normalized SVGs."""
import argparse
from decimal import Decimal
import hashlib
import math
from pathlib import Path
import re
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from blobid import base58, blob_id

SVG = '{http://www.w3.org/2000/svg}'
NUMBER = re.compile(r'[-+]?(?:[0-9]*\.)?[0-9]+(?:[eE][-+]?[0-9]+)?')


def commands(d):
    # Absolute, explicit commands only. One closed compound path, nonzero winding.
    result = bytearray()
    xs, ys = [], []
    i = 0
    pen = None

    def number():
        nonlocal i
        while i < len(d) and d[i] in ' \t\r\n':
            i += 1
        token = NUMBER.match(d, i)
        if not token:
            raise ValueError(f'expected coordinate at {i}')
        i = token.end()
        x = float(token.group())
        if not 0 <= x <= 16:
            raise ValueError('coordinate outside the icon design range')
        return x

    def point():
        return complex(number(), number())

    def emit(op, *points):
        result.append(op)
        for p in points:
            xs.append(p.real)
            ys.append(p.imag)
            # Keep the float control's eight decimal places before packing as f32.
            result.extend(struct.pack('<ff', round(p.real, 8), round(p.imag, 8)))
        if len(result) > 8192 - 4:
            raise ValueError('path exceeds generator input limit')

    # Split until the cubic differs from the quadratic by at most 1/128 unit.
    def cubic(a, b, c, end):
        if abs(a - 3*b + 3*c - end) / (12 * math.sqrt(3)) <= 1/128:
            emit(2, (3*(b+c) - a - end)/4, end)
        else:
            m = (a + 3*b + 3*c + end)/8
            cubic(a, (a+b)/2, (a+2*b+c)/4, m)
            cubic(m, (b+2*c+end)/4, (c+end)/2, end)

    while i < len(d):
        op = d[i]
        i += 1
        if op.isspace():
            continue
        if op == 'M' and pen is None:
            pen = point()
            emit(0, pen)
        elif pen is None or op not in 'LHVQCZ':
            raise ValueError(f'unexpected command {op!r} at {i-1}')
        elif op == 'Z':
            emit(3)
            pen = None
        elif op == 'C':
            b, c, end = point(), point(), point()
            cubic(pen, b, c, end)
            pen = end
        elif op == 'Q':
            control, pen = point(), point()
            emit(2, control, pen)
        else:
            if op == 'H':
                pen = complex(number(), pen.imag)
            elif op == 'V':
                pen = complex(pen.real, number())
            else:
                pen = point()
            emit(1, pen)
    if pen is not None or not result:
        raise ValueError('expected closed contours')
    return result, (min(xs), min(ys), max(xs), max(ys))


def drawing(file):
    # Parsing just the element tree would silently drop xml-stylesheet.
    with file.open('rb') as stream:
        document = ET.iterparse(stream, events=('pi',))
        for _ in document:
            raise ValueError('unexpected XML processing instruction')
    root = document.root
    if (root.tag != SVG + 'svg' or root.get('viewBox') != '0 0 16 16' or
            root.get('width', '16') != '16' or root.get('height', '16') != '16' or
            root.get('fill', 'none') != 'none' or set(root.attrib) - {'viewBox', 'width', 'height', 'fill'}):
        raise ValueError('expected a plain 16 × 16 SVG frame')
    data = bytearray()
    boxes = []
    for p in root:
        if (p.tag != SVG + 'path' or len(p) or set(p.attrib) - {'d', 'fill', 'style', 'fill-rule'} or
                p.get('fill') != 'black' or p.get('fill-rule', 'nonzero') != 'nonzero' or
                p.get('style', '') not in ('', 'fill:black;fill-opacity:1;')):
            raise ValueError('expected opaque black paths with nonzero fill')
        path, box = commands(p.get('d', ''))
        # Independent paint operations are only safe to combine when disjoint.
        x, y, right, bottom = box
        for x0, y0, x1, y1 in boxes:
            if x < x1 and y < y1 and right > x0 and bottom > y0:
                raise ValueError('combine overlapping paths in the artwork')
        boxes.append(box)
        data.extend(path)
        if len(data) > 8192 - 4:
            raise ValueError('drawing exceeds generator input limit')
    if not data:
        raise ValueError('empty drawing')
    return data


def inputs(folder, names):
    if not 1 <= len(names) <= 256:
        raise ValueError('expected 1–256 names in collection order')
    files = {p.name for p in folder.iterdir()}
    paths = {}
    for name in names:
        if name == '•••':
            variant = 'More'
        elif re.fullmatch('[a-z][a-z0-9]*(-[a-z0-9]+)*', name):
            variant = ''.join(part.capitalize() for part in name.split('-'))
        else:
            raise ValueError(f'invalid concept name {name!r}')
        if variant in paths or variant in ('Icon', 'None', 'Some'):
            raise ValueError(f'duplicate or reserved name {variant}')
        file = folder / f'concept={name}.svg'
        if file.name not in files:  # Require exact case on macOS too.
            raise ValueError(f'missing {file}')
        try:
            paths[variant] = drawing(file)
        except (ValueError, ET.ParseError) as e:
            raise ValueError(f'{file}: {e}') from e
    return paths


def read(peer, n):
    data = bytearray()
    while len(data) < n:
        part = peer.recv(n - len(data))
        if not part:
            raise ValueError('incomplete response from Garden')
        data.extend(part)
    return data


def prepare(paths, tmp, port):
    tree = tmp / 'src'
    (tree / 'std/outline').mkdir(parents=True)
    for file in ('prelude.g', 'std.g', 'std/mailbox.g', 'std/outline.g', 'std/outline/crossings.g'):
        shutil.copyfile(Path('src') / file, tree / file)
    shutil.copyfile(Path(__file__).with_name('prepare.g'), tree / 'prepare.g')
    with (tmp / 'app.c').open('wb') as f:
        subprocess.run(['_build/lang', 'build', tree, 'prepare.main'], check=True, stdout=f)
    subprocess.run(['_build/app-backend', '--direct', '_build/app.env', tmp / 'app.c', tmp], check=True)
    # Start a disposable Garden instance with its own peer port.
    cmd = ['_build/vzrun', '_build/linux/Image', '_build/initramfs.cpio',
           'console=hvc0 share=garden driver_async_probe=virtio-pci peer=0 first=1 '
           f'-- /garden/{tmp}/app.bin /garden/_build/apps/init.bin',
           '2048', '4', f'share={Path.cwd()}', 'disk=_build/store.img', 'incognito=1', f'peer={port.absolute()}']
    # Each word is one RGBA8 texel. Only the entire collection is row-aligned.
    # A singleton is the original std.ui.vector.send texture at word zero.
    multiple = len(paths) > 1
    geometry = bytearray(4 * (len(paths) + 1) if multiple else 0)
    bounds = []
    with (tmp / 'console').open('w+b') as log, socket.socket(socket.AF_UNIX) as peer:
        name = 'startup'
        vm = subprocess.Popen(cmd, stdout=log, stderr=subprocess.STDOUT)
        try:
            peer.settimeout(30)
            deadline = time.monotonic() + 15
            while True:
                try:
                    peer.connect(str(port))
                    break
                except (FileNotFoundError, ConnectionRefusedError):
                    if vm.poll() is not None or time.monotonic() >= deadline:
                        raise
                    time.sleep(.02)
            if read(peer, 1) != b'R':
                raise ValueError('expected Garden preparation program')
            for index, (name, data) in enumerate(paths.items()):
                if multiple:
                    struct.pack_into('<I', geometry, 4 * index, len(geometry) // 4)
                peer.sendall(struct.pack('<I', len(data)) + data)
                size, *box = struct.unpack('<I4f', read(peer, 20))
                # std.outline.MAX_ROWS is 21 at the current 256-curve limit.
                if not 0 < size <= 21 * 256 or min(box[2:]) <= 0 or not all(map(math.isfinite, box)):
                    raise ValueError(f'invalid shape {name}')
                bounds.append(box)
                geometry.extend(read(peer, 4 * size))
            peer.sendall(bytes(4))
            status = vm.wait(timeout=30)
            log.seek(0)
            console = log.read()
            if status or b'cell 0: exit 0:' not in console or b': fault:' in console:
                raise ValueError('Garden preparation failed')
        except BaseException:
            if vm.poll() is None:
                vm.kill()
                vm.wait()
            print(f'preparing {name} failed', file=sys.stderr)
            log.seek(0)
            sys.stderr.buffer.write(log.read())
            raise
    if multiple:
        struct.pack_into('<I', geometry, 4 * len(paths), len(geometry) // 4)
    geometry.extend(bytes(-len(geometry) % 1024))
    return geometry, bounds


def source(names, geometry, bounds):
    variants = ' | '.join(f'{name}#{i}' for i, name in enumerate(names))
    lines = ['-- Generated by tools/ui-assets/outlines.py. Design box (0, 0, 16, 16).',
             'const SIZE int = 16', f'const COUNT int = {len(names)}',
             f'const GEOMETRY str = blob "{base58(blob_id(geometry))}"', '',
             f'type Icon = enum#u32 {variants}', '',
             'fn bounds icon Icon -> std.outline.Bounds = match icon {']
    for name, box in zip(names, bounds, strict=True):
        # Nine significant digits round-trip f32. G needs plain decimals.
        fields = ', '.join(format(Decimal(format(v, '.9g')), 'f') for v in box)
        lines.append(f'  {name} => std.outline.Bounds {{ {fields} }}')
    return '\n'.join(lines + ['}', ''])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('art', type=Path)
    parser.add_argument('list', type=Path, help='one concept per line, in index order')
    parser.add_argument('output', type=Path, help='new directory for icons.g and icons.bin')
    args = parser.parse_args()
    if args.output.exists():
        parser.error('output directory already exists')
    paths = inputs(args.art, args.list.read_text(encoding='utf-8').splitlines())
    # Keep the Unix socket path short even in a deep worktree.
    with tempfile.TemporaryDirectory(dir=Path('_build').absolute()) as directory, \
            tempfile.TemporaryDirectory(dir='/tmp') as sockets:
        tmp = Path(directory).relative_to(Path.cwd())
        geometry, bounds = prepare(paths, tmp, Path(sockets) / 'peer')
        text = source(paths, geometry, bounds)
        # Parse and type-check the actual output before publishing either file.
        (tmp / 'src/generated.g').write_text(text)
        subprocess.run(['_build/lang', 'check', tmp / 'src', 'generated.bounds'], check=True,
                       stdout=subprocess.DEVNULL)
        with tempfile.TemporaryDirectory(dir=args.output.parent) as staging:
            pair = Path(staging) / 'pair'
            pair.mkdir()
            (pair / 'icons.g').write_text(text)
            (pair / 'icons.bin').write_bytes(geometry)
            pair.rename(args.output)
        print(len(paths), 'shapes,', len(geometry), 'bytes, SHA-256', hashlib.sha256(geometry).hexdigest())


if __name__ == '__main__':
    try:
        main()
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
