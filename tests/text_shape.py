"""Compare a tests.text console transcript with HarfBuzz on Garden's actual sfnt."""
import base64
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CASES = {
    "AV": b"AV", "office": b"office", "arrow": b"->", "accent": "x́".encode(),
    "stack": "x́́".encode(), "context": b"I->", "compose": "í".encode(), "empty": b"",
    "chained": b"[AVATAR] A  (  Affine) :-) <-0 <-",
    "arrowmark": "->́".encode(),
    "shy": "a­V".encode(),
    "shylig": "-­>".encode(),
    "shymark": "x­́".encode(),
    "diaeresis": "Ä".encode(),
    "missingcmap": "Ć".encode(),
    "aringacute": "Ǻ".encode(),
    "reordered": "ḉ".encode(),
    "ordered": "ḉ".encode(),
    "reorderedcomposite": "ḉ".encode(),
    "unblocked": "ȩ́".encode(),
    "blocked": "a̅́".encode(),
    "aliasmark": "x\u0341".encode(),
    "joiner": "c\u0301\u034f\u0327".encode(),
    "joinerlig": "-\u034f>".encode(),
    "joinedtail": "->\u034f".encode(),
    "vector": "x\u20d7".encode(),
    "zwspace": "x\u200bx".encode(),
    "wordjoin": "x\u2060x".encode(),
    "bom": "x\ufeffx".encode(),
    "zwlig": "-\u200b>".encode(),
    "nonjoin": "-\u200c>".encode(),
    "zwjoin": "-\u200d>".encode(),
    "zwmark": "x\u200d\u0301".encode(),
    "nonjoinmark": "x\u200c\u0301".encode(),
    "variant": "x\ufe0e".encode(),
    "controlmark": "x\u2060\u0301".encode(),
    "malformed": bytes.fromhex("c1 81 ed a0 80 f4 90 80 80 41"),
    "truncated": bytes.fromhex("c3 a9 ff c3"),
}


def font_bytes():
    data = bytearray()
    source = (ROOT / "src/std/text/inter.g").read_text()
    for offset, quoted in re.findall(r'^  unpack out (\d+) (".*")$', source, re.MULTILINE):
        assert len(data) == int(offset)
        data.extend(base64.a85decode(json.loads(quoted)))
    assert len(data) == int(re.search(r"const SIZE int = (\d+)", source)[1])
    return data


def shape(font, text, features="ccmp,locl,calt,liga,kern,mark,mkmk", weight=400):
    cmd = ["hb-shape", "--shapers=ot", "--script=latn", "--language=en", "--direction=ltr",
           "--font-size=2048", f"--variations=wght={weight}", "--utf8-clusters",
           "--no-glyph-names", "--features=" + features, "--output-format=json", str(font)]
    result = subprocess.check_output(cmd, input=text + b"\n").strip()
    return json.loads(result or b"[]")


if __name__ == "__main__":
    transcript = Path(sys.argv[1]).read_text().splitlines()
    data = font_bytes()
    print("Garden sfnt SHA-256", hashlib.sha256(data).hexdigest())
    with tempfile.TemporaryDirectory() as folder:
        font = Path(folder) / "Garden.ttf"
        font.write_bytes(data)
        for name, text in CASES.items():
            [line] = [s for s in transcript if s.split()[:2] == ["shape", name]]
            garden = [tuple(map(int, g.split(","))) for g in line.split()[2:]]
            reference = shape(font, text)
            assert all(g["ay"] == 0 for g in reference)
            expected = [tuple(g[k] for k in ("g", "cl", "ax", "dx", "dy")) for g in reference]
            assert garden == expected, (name, garden, expected)
            print(name, garden)
        assert len(shape(font, b"->", "calt=0")) == 2
        assert len(shape(font, b"->")) == 1
