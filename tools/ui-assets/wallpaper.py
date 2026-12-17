"""Unpack Home's Display P3 wallpaper and 48px controls without color conversion."""
from pathlib import Path
import struct
import sys
import zlib


def paeth(a, b, c):
    da, db, dc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
    if da <= db and da <= dc:
        return a
    return b if db <= dc else c


source, output = map(Path, sys.argv[1:])
png = source.read_bytes()
if png[:8] != b"\x89PNG\r\n\x1a\n":
    raise SystemExit(f"{source}: expected PNG")
chunks = bytearray()
offset = 8
while offset < len(png):
    size, kind = struct.unpack_from(">I4s", png, offset)
    end = offset + 8 + size
    if zlib.crc32(png[offset + 4:end]) != struct.unpack_from(">I", png, end)[0]:
        raise SystemExit(f"{source}: invalid {kind} checksum")
    data = png[offset + 8:end]
    if kind == b"IHDR" and data != struct.pack(">IIBBBBB", 1536, 1024 + 48, 8, 6, 0, 0, 0):
        raise SystemExit(f"{source}: expected 1536x1072 non-interlaced RGBA8")
    if kind == b"IDAT":
        chunks.extend(data)
    offset = end + 4

stride = 1536 * 4
rows = zlib.decompress(chunks)
if len(rows) != (stride + 1) * 1072:
    raise SystemExit(f"{source}: wrong number of scanline bytes")
above = bytes(stride)
with output.open("wb") as out:
    for start in range(0, len(rows), stride + 1):
        mode = rows[start]
        row = bytearray(rows[start + 1:start + 1 + stride])
        if mode > 4:
            raise SystemExit(f"{source}: unknown PNG filter {mode}")
        if mode:
            for x in range(stride):
                a = row[x - 4] if x >= 4 else 0
                b = above[x]
                if mode == 1:
                    prediction = a
                elif mode == 2:
                    prediction = b
                elif mode == 3:
                    prediction = (a + b) // 2
                else:
                    prediction = paeth(a, b, above[x - 4] if x >= 4 else 0)
                row[x] = (row[x] + prediction) & 255
        out.write(row)
        above = row
