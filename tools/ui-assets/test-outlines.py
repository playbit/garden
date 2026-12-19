"""Run with python3 -B tools/ui-assets/test-outlines.py after gmake."""
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

import outlines


def svg(path):
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16">{path}</svg>'


def generate(folder, name, names):
    manifest = folder / 'order'
    manifest.write_text('\n'.join(names))
    dest = folder / name
    subprocess.run([sys.executable, '-B', outlines.__file__, folder, manifest, dest], check=True)
    data = (dest / 'icons.bin').read_bytes()
    source = (dest / 'icons.g').read_text()
    assert f'blob "{outlines.base58(outlines.blob_id(data))}"' in source
    if len(names) == 1:
        assert struct.unpack_from('<I', data)[0] >= 19 * 512
        return source, [data]
    offsets = struct.unpack_from(f'<{len(names)+1}I', data)
    assert offsets[0] == len(names) + 1
    assert all(i < j for i, j in zip(offsets, offsets[1:]))
    end = 4 * offsets[-1]
    assert data[end:] == bytes(-end % 1024)
    return source, [data[i*4:j*4] for i, j in zip(offsets, offsets[1:])]


with tempfile.TemporaryDirectory() as tmp:
    art = Path(tmp)
    frame = '<path fill="black" d="M2 2H14V14H2ZM5 5V11H11V5Z"/>'
    (art / 'concept=frame.svg').write_text(svg(frame))
    (art / 'concept=cap.svg').write_text(svg('<path fill="black" d="M1 9C1 1 15 1 15 9Z"/>'))
    for names in (['missing'], ['frame', 'frame'], ['frame'] * 257):
        try:
            outlines.inputs(art, names)
        except ValueError:
            continue
        raise AssertionError(names)

    stylesheet = '<?xml-stylesheet type="text/css" href="data:text/css,path%7Bdisplay:none%7D"?>'
    for unsupported in [stylesheet + svg(frame), svg(frame + frame), svg(frame.replace('black', 'white')),
                        svg('<rect/>'), svg(frame.replace('H2Z', 'H2')), svg(frame.replace('/>', ' stroke="black"/>'))]:
        (art / 'concept=test.svg').write_text(unsupported)
        try:
            outlines.inputs(art, ['test'])
        except ValueError:
            continue
        raise AssertionError(unsupported)

    single, one = generate(art, 'single', ['frame'])
    pair, two = generate(art, 'pair', ['cap', 'frame'])
    assert one[0] == two[1] + bytes(-len(two[1]) % 1024)
    assert two[0] != two[1]
    assert 'Frame#0' in single and 'Cap#0 | Frame#1' in pair
    for source in [single, pair]:
        assert 'Frame => std.outline.Bounds { 0.5, 0.5, 15, 15 }' in source
