"""Transcode the checked-in generator outputs so no external UCD or Swift is needed."""
import json
from pathlib import Path
import re
import struct
import sys

sys.path.insert(0, 'tools')
from blobid import base58, blob_id


def numbers(text, widths):
    assert len(text) % sum(widths) == 0
    it = iter(text)
    for _ in range(len(text) // sum(widths)):
        row = []
        for width in widths:
            value = 0
            for _ in range(width):
                digit = ord(next(it)) - 48
                assert 0 <= digit < 64
                value = value * 64 + digit
            row.append(value)
        yield row


def generate(tree):
    blobs = {}

    def constant(name, data):
        key = blob_id(data)
        blobs[key] = data
        print(name, len(data), base58(key))
        return f'const {name} str = blob "{base58(key)}"\n'

    data = tree / 'std/text/unicode/data.g'
    header, tail = data.read_text().split('fn ranges')
    pieces = tail.split('}', 1)[0].splitlines()[1:]
    ranges = ''.join(json.loads(line[line.index('"'):]) for line in pieces)
    records = dict(re.findall(r'const (\w+) str = (".*")', tail))
    rows = list(numbers(ranges, [4, 5]))
    assert [r[0] for r in rows[160::160]] == [int(n, 16) for n in re.findall(r'cp < 0x(\w+)', tail)]
    header += constant('RANGES', b''.join(struct.pack('<II', *row) for row in rows))
    for name, widths, fmt in [('CJK_SCRIPTS', [4, 1], '<IB'), ('DECOMPOSITIONS', [4, 3, 1], '<IHBx'),
                              ('SPELLINGS', [4], '<I'), ('COMPOSITIONS', [4, 4, 4], '<III')]:
        rows = numbers(json.loads(records[name]), widths)
        header += constant(name, b''.join(struct.pack(fmt, *row) for row in rows))
    data.write_text(header)

    reader = tree / 'std/text/unicode.g'
    s = reader.read_text()
    s = s[:s.index('-- Each sorted')] + s[s.index('fn properties'):]
    s = s[:s.index('  let d = data.ranges')] + '''  let d = data.RANGES
  var lo = 0
  var hi = d.len / 8
  while lo + 1 < hi {
    let mid = (lo + hi) / 2
    if cp < load u32 d (mid * 8) then hi = mid else lo = mid
  }
  load u32 d (lo * 8 + 4)
}

''' + s[s.index('-- OpenType'):]
    s = s[:s.index('    var start =')] + '''    if cp < load u32 d (mid * 5) then hi = mid else lo = mid
  }
  int d[lo * 5 + 4]
}
'''
    reader.write_text(s)
    cjk = tree / 'std/text/cjk.g'
    s = cjk.read_text()
    s = s[:s.index('fn packed')] + s[s.index('fn decompose'):]
    s = s.replace('packed d (mid * 8) 4', 'int (load u32 d (mid * 8))')
    s = s.replace('packed d (mid * 8 + 4) 3', 'int (load u16 d (mid * 8 + 4))')
    s = s.replace('int d[mid * 8 + 7] - 48', 'int d[mid * 8 + 6]')
    s = re.sub(r'u32 \(packed (\S+) (\([^)]+\)) 4\)', r'load u32 \1 \2', s)
    assert 'packed' not in s
    cjk.write_text(s)

    icons = tree / 'std/ui/icons.g'
    s = icons.read_text()
    runs = bytearray()
    cells = re.findall(r'icon px (\d+) "([^"]+)"', s)
    assert len(cells) == 71
    for i, (index, cell) in enumerate(cells):
        assert int(index) == i and re.fullmatch(r'([a-p]\d*)+', cell)
        pixels = 0
        for level, count in re.findall(r'([a-p])(\d*)', cell):
            n = int(count or 1)
            pixels += n
            while n:
                length = min(16, n)
                runs.append((ord(level) - 97) * 16 + length - 1)
                n -= length
        assert pixels == 4096
    icons.write_text(s[:s.index('-- The icons in the order')] + constant('RUNS', runs) + '''
fn atlas px view byte = {
  var k = 0
  for run in RUNS {
    let i = k / (PX * PX)
    let a = int run / 16
    let n = int run % 16 + 1
    let x0 = srcx i
    let black = srcy i false
    let white = srcy i true
''' + s[s.index('    if a != 0 then {'):].replace('j / PX', 'j / PX % PX'))
    return blobs
