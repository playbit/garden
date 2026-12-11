"""Generate the character properties used by Garden's text shaper, grapheme iterator and line breaking.

Pass a Unicode 16.0.0 UCD directory containing UnicodeData.txt,
auxiliary/GraphemeBreakProperty.txt, DerivedCoreProperties.txt, emoji/emoji-data.txt,
LineBreak.txt, EastAsianWidth.txt, Scripts.txt and DerivedNormalizationProps.txt.
"""
import hashlib
import json
from pathlib import Path
import sys

ucd = Path(sys.argv[1])
info = [0] * 0x110000
assigned = bytearray(len(info))
MARK, IGNORABLE = 1 << 8, 1 << 9


def lines(name, digest):
    data = (ucd / name).read_bytes()
    if hashlib.sha256(data).hexdigest() != digest:
        sys.exit(f"expected Unicode 16.0.0 {name}")
    return data.decode().splitlines()


canonical = {}
for line in lines("UnicodeData.txt", "ff58e5823bd095166564a006e47d111130813dcf8bf234ef79fa51a870edb48f"):
    cp, name, category, rank, *_ = line.split(";")
    point = int(cp, 16)
    decomposition = line.split(";")[5]
    if decomposition and not decomposition.startswith("<"):
        canonical[point] = tuple(int(value, 16) for value in decomposition.split())
    if name.endswith(", First>"):
        first = point
    elif name.endswith(", Last>"):
        assigned[first:point + 1] = bytes([1]) * (point + 1 - first)
    assigned[point] = 1
    info[point] = int(rank) | (MARK if category.startswith("M") else 0)
    if category == "Pi":
        info[point] |= 1 << 24
    elif category == "Pf":
        info[point] |= 1 << 25


def properties(name, digest, flags, target=info):
    for line in lines(name, digest):
        fields = [f.strip() for f in line.partition("#")[0].split(";")]
        flag = flags.get(tuple(fields[1:]))
        if flag is None:
            continue
        ends = fields[0].split("..")
        for cp in range(int(ends[0], 16), int(ends[-1], 16) + 1):
            target[cp] |= flag


# Hangul LV and LVT syllables alternate algorithmically in their block.
breaks = {"Control": 1, "CR": 1, "LF": 1, "Extend": 2, "ZWJ": 3, "SpacingMark": 4,
          "Prepend": 5, "Regional_Indicator": 6, "L": 7, "V": 8, "T": 9}
properties("auxiliary/GraphemeBreakProperty.txt", "c29360bd6f7132811d701d29069541e827eb44bfc4c8fbde8c370d6982689dc1",
           {(name,): value << 10 for name, value in breaks.items()})
properties("DerivedCoreProperties.txt", "39d35161f2954497f69e08bdb9e701493f476a3d30222de20028feda36c1dabd",
           {("Default_Ignorable_Code_Point",): IGNORABLE, ("InCB", "Consonant"): 1 << 15,
            ("InCB", "Linker"): 2 << 15, ("InCB", "Extend"): 3 << 15})
properties("emoji/emoji-data.txt", "f1365a5173eee18e1f98b240cdc492e84a25f1ce7e0c9d1094eb29c41a22696a",
           {("Extended_Pictographic",): 1 << 14, ("Emoji_Presentation",): 1 << 17})


# LB1 resolves ambiguous, surrogate and unknown scalars to alphabetic (zero).
# Complex-context marks use CM. Letters retain SA for the kit's grapheme
# breaks. H2 and H3 are distinguished algorithmically in the Hangul block.
classes = "AL AK AP AS B2 BA BB BK CB CL CM CP CR EB EM EX GL H2 H3 HL HY ID IN IS JL JT JV LF NL NS NU OP PO PR QU RI SA SP SY VF VI WJ ZW ZWJ".split()
lineclasses = {name: i for i, name in enumerate(classes)}
lineclasses.update(CJ=lineclasses["NS"], H3=lineclasses["H2"])
properties("LineBreak.txt", "e97e4259d0d20fab150b9c7b4b28abfae5cd78ca97e7f4ac6ed20d685d5f4a7c",
           {(name,): value << 18 for name, value in lineclasses.items()})
properties("EastAsianWidth.txt", "43adc76c0686a42cb370764eb8cfe2b2a45b10b855e5572a2db4a0eecce15d5b",
           {(value,): 1 << 26 for value in ("F", "W", "H")})
# Only these four complex-context scripts use Garden's grapheme tailoring.
# The script bit is temporary and is removed before encoding the table.
scriptbit = 1 << 28
properties("Scripts.txt", "9e88f0a677df47311106340be8ede2ecdacd9c1c931831218d2be6d5508e0039",
           {(name,): scriptbit for name in ("Thai", "Lao", "Khmer", "Myanmar")})
for cp, bits in enumerate(info):
    info[cp] &= ~scriptbit
    if bits & (1 << 14) and not assigned[cp]:
        info[cp] |= 1 << 27
    if bits >> 18 & 63 == lineclasses["SA"]:
        if bits & MARK:
            info[cp] = (info[cp] & ~(63 << 18)) | (lineclasses["CM"] << 18)
        elif not bits & scriptbit:
            info[cp] &= ~(63 << 18)  # LB1: other SA letters resolve to AL.


# The Hangul fillers have spacing glyph semantics even on a missing face.
for cp in (0x115f, 0x1160, 0x3164, 0xffa0):
    info[cp] &= ~IGNORABLE


def digits(value, count):
    return "".join(chr(48 + ((value >> (6 * shift)) & 63)) for shift in reversed(range(count)))


# Each change of properties takes nine printable bytes: four for the
# first scalar in the range and five for the properties.
changes = [(cp, flags) for cp, flags in enumerate(info) if cp == 0 or flags != info[cp - 1]]
chunks = [changes[i:i + 160] for i in range(0, len(changes), 160)]
target = Path(__file__).resolve().parents[2] / "src/std/text/unicode/data.g"
with target.open("w") as f:
    f.write("-- Unicode 16.0.0, generated by tools/ui-assets/text-properties.py.\n")
    f.write("-- See tools/ui-assets/Unicode-LICENSE.txt.\n")
    for i, name in enumerate(classes):
        f.write(f"const {name} u32 = {i}\n")
    ascii_classes = "".join(digits(bits >> 18 & 63, 1) for bits in info[:128])
    f.write(f"\nconst ASCII_CLASSES str = {json.dumps(ascii_classes)}\n\n")
    f.write("fn ranges cp u32 -> str = {\n")
    for i, group in enumerate(chunks):
        value = json.dumps("".join(digits(cp, 4) + digits(flags, 5) for cp, flags in group))
        if i + 1 < len(chunks):
            f.write(f"  if cp < 0x{chunks[i + 1][0][0]:X} then return {value}\n")
        else:
            f.write(f"  {value}\n")
    f.write("}\n")

# The scripts for which the Japanese face has OpenType layout systems.
# Common and inherited characters keep the script of the run.
scripts = bytearray(len(info))
names = ("Latin", "Greek", "Cyrillic", "Han", "Hiragana", "Katakana", "Hangul")
ids = (1, 2, 3, 4, 5, 5, 6)
properties("Scripts.txt", "9e88f0a677df47311106340be8ede2ecdacd9c1c931831218d2be6d5508e0039",
           {(name,): number for name, number in zip(names, ids)}, scripts)
records = "".join(digits(cp, 4) + digits(value, 1) for cp, value in enumerate(scripts)
                  if cp == 0 or value != scripts[cp - 1])
with target.open("a") as f:
    f.write(f"\nconst CJK_SCRIPTS str = {json.dumps(records)}\n")


# Both tables come from canonical decompositions. Store the fully expanded
# spelling for fallback and only the primary, non-excluded pairs for NFC.
excluded = set()
for line in lines("DerivedNormalizationProps.txt", "4d4c03892dea9146d674b686e495df2d55a28d071ac474041d73518f887abddc"):
    fields = [field.strip() for field in line.partition("#")[0].split(";")]
    if fields[1:2] == ["Full_Composition_Exclusion"]:
        ends = fields[0].split("..")
        excluded.update(range(int(ends[0], 16), int(ends[-1], 16) + 1))

def expand(cp):
    return sum((expand(part) for part in canonical[cp]), ()) if cp in canonical else (cp,)

spellings = []
decompositions = []
pairs = []
for cp, parts in sorted(canonical.items()):
    spelling = expand(cp)
    decompositions.append(digits(cp, 4) + digits(len(spellings), 3) + digits(len(spelling), 1))
    spellings.extend(spelling)
    if len(parts) == 2 and cp not in excluded:
        pairs.append((*parts, cp))
with target.open("a") as f:
    for name, value in (
        ("DECOMPOSITIONS", "".join(decompositions)),
        ("SPELLINGS", "".join(digits(cp, 4) for cp in spellings)),
        ("COMPOSITIONS", "".join(digits(a, 4) + digits(b, 4) + digits(c, 4) for a, b, c in sorted(pairs))),
    ):
        f.write(f"\nconst {name} str = {json.dumps(value)}\n")
