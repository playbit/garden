"""Build the original three-glyph specimen with the shared Noto renderer."""
import json
import sys
from pathlib import Path

from fontTools.ttLib import TTFont

HERE = Path(__file__).resolve().parent
ASSETS = HERE.parents[1] / "tools/ui-assets/colr"
sys.path.insert(0, str(ASSETS))
from prepare_page import Program, emit

font = TTFont(HERE / "Noto-subset.ttf")
program = Program(font, 3)
for i, gid in enumerate((4, 11, 7)):
    program.compile(i, font.getGlyphName(gid))
with Path(sys.argv[1]).open("w") as out:
    emit(out, "paints", program.data)
    emit(out, "curves", program.geometry)
    stages = (HERE / "paint.wgsl").read_text()
    out.write(f"\nconst SHADER str = {json.dumps(stages)}\n")
