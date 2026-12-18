"""Read only the flat, opaque subset of the measured export."""
from hashlib import sha256
from pathlib import Path
import math
import re
import struct
import xml.etree.ElementTree as ET


def path(d, fixed):
    tokens = re.findall(r'[a-zA-Z]|[-+]?(?:\d*\.)?\d+(?:[eE][-+]?\d+)?', d)
    assert ''.join(tokens) == re.sub(r'[,\s]', '', d)
    tokens.reverse()
    out = bytearray()

    def point():
        return complex(float(tokens.pop()), float(tokens.pop()))

    def put(p):
        # Match the eight-place G literals of the original probe.
        if fixed:
            out.extend(struct.pack('<hh', round(p.real*1024), round(p.imag*1024)))
            return
        out.extend(struct.pack('<ff', round(p.real, 8), round(p.imag, 8)))

    def cubic(a, b, c, d):
        if abs(a - 3*b + 3*c - d) / (12 * math.sqrt(3)) <= 1/128:
            out.append(2)
            put((3*(b+c) - a - d) / 4)
            put(d)
        else:
            m = (a + 3*b + 3*c + d) / 8
            cubic(a, (a+b)/2, (a+2*b+c)/4, m)
            cubic(m, (b+2*c+d)/4, (c+d)/2, d)

    while tokens:
        cmd = tokens.pop()
        if cmd == 'M':
            start = cur = point()
            out.append(0)
            put(cur)
        elif cmd in ('H', 'V', 'L'):
            if cmd == 'H':
                cur = complex(float(tokens.pop()), cur.imag)
            elif cmd == 'V':
                cur = complex(cur.real, float(tokens.pop()))
            else:
                cur = point()
            out.append(1)
            put(cur)
        elif cmd == 'C':
            b, c, end = point(), point(), point()
            cubic(cur, b, c, end)
            cur = end
        elif cmd == 'Z':
            out.append(3)
            cur = start
        else:
            raise ValueError(cmd)
    return out


def read(folder):
    files = {f.stem.split('=', 1)[1]: f.read_bytes() for f in sorted(folder.glob('concept=*.svg'), key=lambda p: p.stem)}
    # The concept name selects the reference tile. Bind it to its drawing.
    digest = sha256(b''.join(k.encode() + b'\0' + data + b'\0' for k, data in files.items())).hexdigest()
    if digest != 'd80c0af0beedb7280374d20613c908002fb490e22fd8f1ef095b2dd5999ff165':
        raise SystemExit('Expected the 58 original concept=*.svg files from the measured export')
    stock = [s.split()[0] for s in Path('tools/ui-assets/icons.txt').read_text().splitlines()
             if s.strip() and not s.startswith('#')]
    print('missing', sorted(set(stock) - files.keys()), 'extra', sorted(files.keys() - set(stock)))
    shapes, control = {}, {}
    for name, data in files.items():
        root = ET.fromstring(data)
        assert root.get('viewBox') == '0 0 16 16'
        if not all(e.tag == '{http://www.w3.org/2000/svg}path' and e.get('fill') == 'black'
                   and set(e.attrib) <= {'fill', 'style', 'd'} for e in root):
            print(name, sorted({e.tag.split('}')[-1] for e in root.iter()}))
            continue
        for target, fixed in [(shapes, True), (control, False)]:
            target[name] = b''.join(path(e.attrib['d'], fixed) for e in root) + b'\x04'
    digest = sha256(b''.join(files[k] for k in shapes)).hexdigest()
    assert digest == '1f711bc3441ac6ab1b0685fff07b0fe5a5cabe0a614721c3e766447c1a54ca34'
    common = [k for k in stock if k in shapes]
    assert len(common) == 36 and len(shapes) == 41
    return stock, common, shapes, control


def raster(stock, common):
    # The stock encoder terminates runs at each tile boundary.
    runs = Path('src/std/ui/icons.bin').read_bytes()
    tiles = {}
    pos = 0
    for name in stock:
        first = pos
        pixels = 0
        while pixels < 4096:
            pixels += (runs[pos] & 15) + 1
            pos += 1
        assert pixels == 4096
        tiles[name] = runs[first:pos]
    assert pos == len(runs)
    return b''.join(tiles[k] for k in common)
