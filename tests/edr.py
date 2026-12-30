"""Check Garden's own TIFF strips and PNG samples, independently of ImageIO.

From the repository root after gmake full:
    _build/garden boot -n edr offscreen=1 incognito=1 frames=2 compositor=0 gateway=1 gpu=2 \
        _build/apps/compositor.g.bin _build/apps/gateway.g.bin _build/apps/gpu.g.bin _build/tests/edr.g.bin
After the compositor reports its second pictured frame in _build/edr.console:
    _build/garden shot -n edr 0 0 3 3 -f /tmp/probes.tif
    _build/garden shot -n edr 0 0 3 3 -f /tmp/probes.png
    python3 tests/edr.py /tmp/probes.tif /tmp/probes.png _build/frames/2.png
    _build/garden halt -n edr
The Display's first frame is drawn empty when the gateway's tree object
arrives, before the client's present: the second holds the probes.
A whole-display capture with the same origin works too.
For the cross-client resource probe, append a second edr.g.bin to the boot
command. Once both cells have drawn, save a full-scene TIFF and run:
    python3 tests/edr.py --two-clients /tmp/two-probes.tif
"""

import struct
import sys
import zlib
from pathlib import Path


def tiff(path):
    data = Path(path).read_bytes()
    endian = {b"MM": ">", b"II": "<"}[data[:2]]

    def unpack(fmt, offset):
        return struct.unpack_from(endian + fmt, data, offset)

    magic, table = unpack("HI", 2)
    assert magic == 42
    tags = {}
    for i in range(unpack("H", table)[0]):
        entry = table + 2 + i * 12
        tag, kind, n = unpack("HHI", entry)
        pos = entry + 8
        if kind in (3, 4):
            fmt = "H" if kind == 3 else "I"
            if n * struct.calcsize(fmt) > 4:
                pos = unpack("I", pos)[0]
            tags[tag] = unpack(str(n) + fmt, pos)
        elif tag == 34675:  # ICC profile
            start = unpack("I", pos)[0]
            tags[tag] = data[start : start + n]
    assert tags[258] == (16,) * 4 and tags[339] == (3,) * 4
    assert tags[259] == (1,) and tags[262] == (2,) and tags[277] == (4,)
    assert tags[338] == (1,)
    profile = tags[34675]
    assert profile[36:40] == b"acsp"
    for i in range(struct.unpack_from(">I", profile, 128)[0]):
        name, start, size = struct.unpack_from(">4sII", profile, 132 + 12 * i)
        if name == b"cicp":
            # H.273 primaries 12 = Display P3, transfer 8 = linear.
            assert profile[start : start + size][8:10] == bytes((12, 8))
            break
    else:
        raise AssertionError("expected the linear Display P3 profile's color identifiers")
    width, height = tags[256][0], tags[257][0]
    pixels = b"".join(data[p : p + n] for p, n in zip(tags[273], tags[279]))
    assert len(pixels) == width * height * 8

    def sample(x, y):
        channels = struct.unpack_from(endian + "4H", pixels, (y * width + x) * 8)
        return sum(c << (i * 16) for i, c in enumerate(channels))

    return width, sample


def png_rows(path, *, require_srgb=False):
    """The RGB bytes of an unfiltered screenshot and its row pitch."""
    data = Path(path).read_bytes()
    assert data[:8] == b"\x89PNG\r\n\x1a\n"
    width, height, depth, color = struct.unpack_from(">IIBB", data, 16)
    assert (depth, color) == (8, 2)
    idat = bytearray()
    srgb = None
    off = 8
    while off < len(data):
        size, kind = struct.unpack_from(">I4s", data, off)
        if kind == b"IDAT":
            idat.extend(data[off + 8 : off + 8 + size])
        elif kind == b"sRGB":
            srgb = data[off + 8 : off + 8 + size]
        off += 12 + size
    if require_srgb:
        assert srgb == b"\0", "expected a perceptual sRGB PNG"
    rows = zlib.decompress(idat)
    pitch = 1 + 3 * width
    assert len(rows) == pitch * height and rows[::pitch] == bytes(height)
    return rows, pitch


def png(path, *, require_srgb=False):
    rows, pitch = png_rows(path, require_srgb=require_srgb)
    return lambda x, y: tuple(rows[y * pitch + 1 + x * 3 : y * pitch + 4 + x * 3])


def check_pixel(got, expected):
    # Two binary16 stores with a nonlinear transfer between them. Require
    # exact alpha and zeros. Relative error also protects the subnormal.
    actual = struct.unpack("<4e", got.to_bytes(8, "little"))
    target = struct.unpack("<4e", expected.to_bytes(8, "little"))
    assert actual[3] == target[3], (actual, target)
    for value, reference in zip(actual[:3], target[:3]):
        assert abs(value - reference) <= 0.0025 * abs(reference), (actual, target)


if __name__ == "__main__":
    if sys.argv[1] == "--two-clients":
        width, pixel = tiff(sys.argv[2])
        # The two cells can reach the compositor in either order.
        black, green = sorted((pixel(3, 0), pixel(width // 2 + 3, 0)))
        assert green == 0x3C0000003C000000
        r, g, b, a = struct.unpack("<4e", black.to_bytes(8, "little"))
        assert r == g == b == 0 and round(a * 255) == 60
        # Both clients reached PRESENT with the rest of their nodes intact.
        assert pixel(0, 0) == pixel(width // 2, 0)
        check_pixel(pixel(0, 0), 0x3C003801B4004000)
        print("edr: two clients rendered their own interpretation of the same image bytes")
        sys.exit(0)
    _, hdr = tiff(sys.argv[1])
    for (x, y), expected in {
        (0, 0): 0x3C003801B4004000,  # +Inf alpha fill, with -Inf and NaN overlays
        (2, 0): 0x3C000001B4004000,  # subnormal blue, alpha clamped at both ends
        (0, 1): 0x3C003801B4004000,  # +Inf alpha image texel
        (1, 1): 0,                   # NaN alpha image texel
        (2, 1): 0x38003401B0003C00,  # box-filtered premultiplied samples
        (1, 2): 0x3C00380038003800,  # black and white RGBA8 samples
    }.items():
        check_pixel(hdr(x, y), expected)
    # White at half opacity over black gives encoded 0.5, unlike the
    # linear average of adjacent white and black texels at (1, 2).
    r, g, b, a = struct.unpack("<4e", hdr(1, 0).to_bytes(8, "little"))
    assert r == g == b and a == 1 and abs(r - ((0.5 + 0.055) / 1.055) ** 2.4) < 0.0005
    # Coverage is one half, ink has alpha 0.5 and red 2.
    coverage = 0.5
    word = lambda v: int.from_bytes(struct.pack("<e", v), "little")
    check_pixel(hdr(0, 2), word(coverage) | word(coverage / 2) << 48)
    # An intermediate encoded channel exercises the SDR texture's transfer curve.
    r, g, b, a = struct.unpack("<4e", hdr(2, 2).to_bytes(8, "little"))
    assert r == g == b and a == 1
    assert abs(r - ((128 / 255 + 0.055) / 1.055) ** 2.4) < 0.001
    preview = png(sys.argv[2], require_srgb=True)
    display = png(sys.argv[3])
    for sdr in (preview, display):
        assert sdr(0, 0) == sdr(0, 1) == (255, 0, 192)  # P3 to sRGB, then clip
        assert sdr(1, 0) in ((127,) * 3, (128,) * 3)
        assert sdr(1, 2) in ((187,) * 3, (188,) * 3)
        assert sdr(2, 2) == (128, 128, 128)
    print("edr: HDR samples, blending, coverage, filtering, sRGB preview and XRGB8888 Display passed")
