"""Project one packed page into the external G corpus test tree."""
import json
import struct
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1] / "tools/ui-assets/colr"))
from prepare_page import emit

source, target = map(Path, sys.argv[1:])
page = source.read_bytes()
inventory = json.loads(source.with_name("index.json").read_text())
gids = {p["file"]: p["gids"] for p in inventory["pages"]}[source.name]
with target.open("w") as out:
    emit(out, "page", struct.unpack(f"<{len(page)//4}I", page))
    emit(out, "gids", gids)
    out.write(f"\nconst SHADER str = {json.dumps((HERE/'paint.wgsl').read_text())}\n")
