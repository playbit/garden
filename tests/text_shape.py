"""Compare a tests.text console transcript with HarfBuzz on Garden's actual sfnt."""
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
    # A run of 32 marks is put in canonical order and one of 33 is left as written.
    "marks32": ("x" + "\u0301\u0327" * 16).encode(),
    "marks33": ("x" + "\u0301\u0327" * 16 + "\u0301").encode(),
    "arrows": b"->->-->=><-->",
    "arrowmarks": "->\u0301->\u034f->\u0301 a\u0327\u0301\u0301\u0301".encode(),
    "malformed": bytes.fromhex("c1 81 ed a0 80 f4 90 80 80 41"),
    "truncated": bytes.fromhex("c3 a9 ff c3"),
}


def font_bytes():
    return (ROOT / "src/std/text/inter.ttf").read_bytes()


def shape(font, text, features="ccmp,locl,calt,liga,kern,mark,mkmk", weight=400, script="latn", language="en"):
    cmd = ["hb-shape", "--shapers=ot", "--script=" + script, "--language=" + language, "--direction=ltr",
           "--font-size=2048", f"--variations=wght={weight}", "--utf8-clusters",
           "--no-glyph-names", "--features=" + features, "--output-format=json", str(font)]
    result = subprocess.check_output(cmd, input=text + b"\n").strip()
    return json.loads(result or b"[]")


def fallback(transcript, emoji, cjk):
    faces = (ROOT / "src/std/text/inter.ttf", emoji, cjk)
    for path, digest in zip(faces[1:], ("b8e25ea68db82f9e4d0aee921f4420be2be39887bd5c893a2ad98710531f9d0c",
                                       "240c9b83bf7b386edbae39995ae7e068ed4583f484d92e4a74c34158b5f27b1a")):
        assert hashlib.sha256(path.read_bytes()).hexdigest() == digest, path
    expected = []
    offset = 0
    for text, face, script in (("Garden ", 0, "latn"), ("🍃", 1, "DFLT"), (" ", 0, "latn"), ("日本語", 2, "hani")):
        raw = text.encode()
        for glyph in shape(faces[face], raw, weight=500, script=script, language="ja" if face == 2 else "en"):
            expected.append((face, glyph["g"], offset + glyph["cl"], glyph["ax"], glyph["dx"], glyph["dy"]))
        offset += len(raw)
    actual = [tuple(map(int, row.split()[1:])) for row in transcript if row.startswith("fallback ")]
    assert actual == expected, (actual, expected)
    shown = [tuple(map(int, row.split()[2:])) for row in transcript if row.startswith("gallery glyph ")]
    assert len(shown) == len(expected), shown
    # The kit emits 26.6 coordinates at a 13.75-unit em.
    def fixed(value):
        return (1 if value >= 0 else -1) * ((abs(value) * 880 + 1024) // 2048)
    pen = 0
    for (gid, x, y), (_, expected_gid, _, advance, dx, dy) in zip(shown, expected):
        assert (gid, x - shown[0][1], y - shown[0][2]) == (expected_gid, fixed(pen + dx), -fixed(dy)), (gid, x, y)
        pen += advance
    print(f"Gallery font sample: {len(actual)} placements across four runs matched HarfBuzz in the shaper and on screen")


if __name__ == "__main__":
    if len(sys.argv) == 5 and sys.argv[1] == "--fallback":
        fallback(Path(sys.argv[2]).read_text().splitlines(), Path(sys.argv[3]), Path(sys.argv[4]))
        sys.exit(0)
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
