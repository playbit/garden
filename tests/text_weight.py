"""Compare the Garden weight cell with FontTools and HarfBuzz on its own sfnt."""
import io
from pathlib import Path
import sys
import tempfile

from fontTools.misc.fixedTools import floatToFixed
from fontTools.pens.recordingPen import DecomposingRecordingPointPen
from fontTools.ttLib import TTFont
from fontTools.varLib.models import normalizeValue, piecewiseLinearMap

from text_shape import font_bytes, shape

SAMPLE = "AV office -> x́́ é ¼ Ac V0 Ai t́́ ½́́ Ấ"


def compare(log):
    data = font_bytes()
    font = TTFont(io.BytesIO(data))
    axis, = font["fvar"].axes
    assert (axis.axisTag, axis.minValue, axis.defaultValue, axis.maxValue) == ("wght", 100, 400, 900)
    lines = log.splitlines()
    with tempfile.TemporaryDirectory() as folder:
        sfnt = Path(folder) / "Inter.ttf"
        sfnt.write_bytes(data)
        for weight in (100, 122, 175, 250, 310, 400, 550, 900):
            linear = floatToFixed(normalizeValue(weight, (100, 400, 900)), 16) / 65536
            mapped = floatToFixed(piecewiseLinearMap(linear, font["avar"].segments["wght"]), 16)
            coord = (mapped + 2) >> 2
            assert f"weight {weight} {coord}" in lines
            ref = shape(sfnt, SAMPLE.encode(), weight=weight)
            metrics = [tuple(g[k] for k in ("g", "cl", "ax", "dx", "dy")) for g in ref]
            rows = [s.split()[2:] for s in lines if s.startswith(f"metrics {weight} ")]
            assert len(rows) == 1
            actual = [tuple(map(int, g.split(","))) for g in rows[0]]
            assert actual == metrics, (weight, actual, metrics)
            glyphs = font.getGlyphSet(location={"wght": coord / 16384}, normalized=True)
            total = 0
            for char in "AOé¼x́":
                name = font.getBestCmap()[ord(char)]
                gid = font.getGlyphID(name)
                pen = DecomposingRecordingPointPen(glyphs)
                glyphs[name].drawPoints(pen)
                points = [args[0] for op, args, kw in pen.value if op == "addPoint"]
                prefix = f"points {weight} {gid} "
                row, = [s[len(prefix):] for s in lines if s.startswith(prefix)]
                got = [tuple(int(i) / 1024 for i in xy.split(",")) for xy in row.split()]
                assert len(points) == len(got)
                for a, b in zip(points, got):
                    assert max(abs(x - y) for x, y in zip(a, b)) < .002, (weight, name, a, b)
                total += len(got)
            print(f"wght {weight}: coord {coord}, {total} outline points, {len(metrics)} glyph placements")
    assert "weight: prepared all instances" in lines


if __name__ == "__main__":
    compare(Path(sys.argv[1]).read_text())
