"""Build bounded pages of color glyphs from the pinned 2D Noto Color Emoji face."""
import hashlib
import json
import struct
import sys
from array import array
from pathlib import Path

from fontTools.ttLib import TTFont
from prepare_page import Program

HERE = Path(__file__).resolve().parent
SHA256 = "b8e25ea68db82f9e4d0aee921f4420be2be39887bd5c893a2ad98710531f9d0c"
PER_PAGE = 64
PAGE_BYTES = 550 * 1024


def words(data):
    values = array('I', data)
    if sys.byteorder != 'little':
        values.byteswap()
    return values.tobytes()


def compile_page(font, group):
    program = Program(font, len(group))
    for slot, gid in enumerate(group):
        try:
            program.compile(slot, font.getGlyphName(gid))
        except Exception as error:
            raise ValueError(f"preparing glyph {gid}") from error
    geometry, paints = words(program.geometry), words(program.data)
    # Count, original glyph IDs, paint and curve byte lengths, then both arrays.
    header = struct.pack("<" + "I"*(len(group)+3), len(group), *group, len(paints), len(geometry))
    return program, header + paints + geometry


def write_page(path, payload):
    temp = path.with_suffix(".tmp")
    temp.write_bytes(payload)
    temp.replace(path)


def pack(out, restore=None):
    fontpath = HERE.parents[2] / "_build/noto/Noto-COLRv1.ttf"
    if hashlib.sha256(fontpath.read_bytes()).hexdigest() != SHA256:
        raise ValueError("unexpected Noto font version")
    font = TTFont(fontpath)
    if restore:
        pages = json.loads((out / "index.json").read_text())["pages"]
        for page in pages:
            if page["file"] == restore:
                _, payload = compile_page(font, page["gids"])
                write_page(out / restore, payload)
                return
        raise ValueError(f"unknown page {restore}")
    records = font["COLR"].table.BaseGlyphList.BaseGlyphPaintRecord
    gids = [font.getGlyphID(r.BaseGlyph) for r in records]
    if len(gids) != 4012 or gids != sorted(set(gids)):
        raise ValueError("expected the 4,012 distinct ordered COLRv1 base glyphs")
    out.mkdir(parents=True, exist_ok=True)
    formats, modes, outlines, pages = set(), set(), set(), []
    groups = [gids[start:start+PER_PAGE] for start in range(0, len(gids), PER_PAGE)]
    while groups:
        group = groups.pop(0)
        program, payload = compile_page(font, group)
        if len(payload) > PAGE_BYTES:
            half = len(group) // 2
            if not half:
                raise ValueError(f"glyph {group[0]} exceeds the page budget")
            groups[:0] = [group[:half], group[half:]]
            continue
        filename = f"page-{len(pages):02d}.bin"
        write_page(out / filename, payload)
        pages.append(dict(file=filename, gids=group))
        formats.update(program.formats)
        modes.update(program.modes)
        outlines.update(name for name, transform in program.masks)
        print(f"{filename}: {len(group)} glyphs, {len(payload)} bytes", flush=True)
    boxes = font["COLR"].table.ClipList.clips
    clips = [boxes[record.BaseGlyph] for record in records]
    bounds = [min(c.xMin for c in clips), min(c.yMin for c in clips),
              max(c.xMax for c in clips), max(c.yMax for c in clips)]
    inventory = dict(font=SHA256, glyphs=len(gids), outlines=len(outlines), bounds=bounds,
                     formats=sorted(formats), composites=sorted(modes), pages=pages)
    (out / "index.tmp").write_text(json.dumps(inventory, indent=1) + "\n")
    (out / "index.tmp").replace(out / "index.json")


if __name__ == "__main__":
    pack(Path(sys.argv[1]), *sys.argv[2:])
