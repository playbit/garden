# ui-assets

`gen.swift` writes `src/std/ui/icons.g` (`std.ui.icons`) and the packed
atlas in `src/std/ui/icons.bin`. Run it by hand
on a Mac, from the repository's root, when an icon changes:

```
swift tools/ui-assets/gen.swift [icons=<png>] [list=<txt>] [out=<dir>]
```

The generator uses `python3 tools/blobid.py` to name the bytes. Commit
the binary and its G declaration together. Run `gmake` to check the
IDs and rebuild the public catalog. The build runs neither generator.

## Inputs

- **The icons**: `icons.png`, the design's 71 icons of 16 by 16 units,
  black on RGB 245, 245, 245, exported from the design at 4x (the
  component set "icon 16x16" of the Figma file, as a PNG at scale 4:
  1472 by 960 pixels), so that an icon is 64 by 64 pixels and whole at
  every scale of the display up to 4. `icons.txt` names each and gives
  the top-left corner of its cell in units. The final entry uses the mark
  from `host/macos/Garden.icon/Assets/garden.svg` with its padding removed. A
  pixel's alpha is `(245 - luminance) / 245`, clamped and kept in 16
  levels. Each byte holds alpha in the high nibble and run length
  minus one in the low nibble. Runs cross rows and stop at cell edges.
  The tool refuses
  when an icon has ink in the eight units around its cell.

## Outline collections

[The collection format](../../docs/scene.md#outline-collections) has a
standalone generator. The kit still uses the atlas above. After `gmake`
on a Mac, run from the root with Python 3.10 or later and a **new** output
directory. Use a list of 1–256 exact concept names, one per line, in
index order. For instance, with the [review export](../../docs/measurements/icon-generator.md)

```sh
printf '%s\n' folder copy > _build/order
python3 -B tools/ui-assets/outlines.py "$ART" _build/order _build/pair
python3 -B tools/ui-assets/test-outlines.py
```

Each name requires `concept=<name>.svg`. Use lower-case hyphenated
names as in `icons.txt`, including its spelling `•••` for More. Extra
files have no effect. Missing inputs, duplicate variants and unsupported
art stop the run. Keep each original 16 × 16 frame. Supply opaque black
paths with nonzero winding and no transform. Use explicit absolute
`M L H V Q C Z` commands, space-separated coordinates in the frame and
closed contours. Cut holes with opposite winding inside a compound path.
Separate paths need disjoint control boxes. Union overlapping fills in
the design file. See [normalization by drawing](../../docs/measurements/icon-art.md#what-the-export-covers).

[The reader](outlines.py) bisects cubics until the quadratic error
bound is at most 1/128 unit. It sends the floating-point paths to
[an offline G program](prepare.g) in one incognito VM. This program
calls the checkout's `std.outline.prepare` at word zero for each drawing.

Keep the output files together. `icons.bin` is the whole padded texture,
256 texels wide and file size / 1,024 rows high. A single shape starts at
word zero, exactly as in `std.ui.vector.send`. For N ≥ 2 the first N + 1
words are absolute little-endian word offsets. Each slice contains the exact
relative words returned by G. Only the final row has zero fill, excluded
from the last offset and included in the texture hash and public blob ID.

`icons.g` declares that blob as `GEOMETRY`. Use the numeric `Icon` value
directly as the shape index in `0..COUNT`. At a design origin (x, y)
with side d, let s = d / SIZE and b = bounds(icon). Place the outline at
(x + s × b.x, y + s × b.y) with size (s × b.w, s × b.h). For Folder at
32 units the origin shifts by (−1.5, −0.5) and the rectangle is 35 × 32.
Keep the 32-unit layout box and let the padded rectangle extend beyond it.

## Inter Variable

`inter.py` embeds an unhinted variable TrueType subset of the upright
`InterVariable.ttf` from the [Inter 4.1 release](https://github.com/rsms/inter/releases/tag/v4.1).
Inter is the intended default face for Garden and Home. The full input is
879,708 bytes, version `4.001;git-9221beed3`, SHA-256
`4989b125924991b90d05b2d16e0e388c48f7d5bb8b30539bbf9c755278d0ccaf`.
The subset covers printable ASCII, printable Latin-1 and U+0301,
with their component and substitution dependencies (284 glyphs). It retains
the Latin default language system, its GSUB, GPOS and GDEF tables, and
the weight variations for outlines, advances, kerning and marks. Inter has no U+FFFD mapping, so malformed
UTF-8 uses glyph zero. The generator pins optical size at 14. Weight ranges from 100 to 900, with
a default of 400.
To reproduce the checked-in font in `src/std/text/inter.ttf`, use the pinned
subsetter in a Python virtual environment.

```sh
python3 -m venv /tmp/garden-font
/tmp/garden-font/bin/pip install fonttools==4.58.5
/tmp/garden-font/bin/python tools/ui-assets/inter.py /path/to/InterVariable.ttf
```

The generated sfnt SHA-256 is
`dc044af5e52fb511d42e7e07407a70b9aab288f090595655dab87617893b5f71`. The release's
[SIL OFL 1.1 license](Inter-LICENSE.txt) applies to the embedded font.

The gallery’s “In bloom” outline uses the regular-weight italic from the
same release and licence. To reproduce its 2,164-byte subset from
`InterVariable-Italic.ttf` (SHA-256
`d6f1f6a172d9e588438db9f986fd5cfad7b30f644374080a8a9d4d91e344586f`),
run HarfBuzz 15.2.0 from the repository root.

```sh
hb-subset /path/to/InterVariable-Italic.ttf --text='In bloom' \
    --variations='opsz=14,wght=400' --no-hinting -o src/sys/ui_gallery/italic.ttf
```

Its SHA-256 is
`93893007b6312ff74089b34fd3f0fbf475b1bf918aebf1b4a055c00d1eb70f9d`.

## Unicode text properties

`text-properties.py` generates `src/std/text/unicode/data.g` and five
independently referenced blobs beside it from the
Unicode 16.0.0 Character Database. It checks the SHA-256 of each input.
Unpack the release archive and pass the directory containing
`UnicodeData.txt` to the generator. [Unicode 16.0.0 UCD](https://www.unicode.org/Public/zipped/16.0.0/UCD.zip)

```sh
python3 tools/ui-assets/text-properties.py /path/to/unpacked/UCD
gmake
```

Commit each changed body with its new declaration. All integer fields
are little-endian. The first 128 bytes of `ranges.bin` are ASCII line
classes, indexed directly. The remaining records and the other files use
these layouts.

| File | Record |
|---|---|
| `ranges.bin` | u32 first scalar, u32 properties |
| `cjk_scripts.bin` | u32 first scalar, u8 script |
| `decompositions.bin` | u32 scalar, u16 spelling index, u8 scalar count, zero byte |
| `spellings.bin` | u32 scalar |
| `compositions.bin` | u32 first scalar, u32 second scalar, u32 result |

The table holds shaping, grapheme and line-break properties. For line
breaking it includes the resolved line-break class, initial and final
quotation marks, East Asian width F/W/H, and unassigned extended
pictographs. Hangul LV/LVT classes are computed from the syllable index.
Garden offers grapheme boundaries within Thai, Lao, Khmer and Myanmar
words. A discretionary soft hyphen stays invisible and offers no break.
[UAX #14, revision 53](https://www.unicode.org/reports/tr14/tr14-53.html)

After `gmake full`, run `python3 tests/text_line_break.py`. It boots the G
implementation and compares every UTF-8 byte position with the pinned
16,672-case fixture. Two Thai boundaries and seven soft-hyphen boundaries
differ from the default rules. The test names each fixture line and byte
and checks its tailored result. Both the property data and the original
annex test file are distributed under the Unicode License V3.
[LineBreakTest.txt](https://www.unicode.org/Public/16.0.0/ucd/auxiliary/LineBreakTest.txt) · [Unicode License V3](Unicode-LICENSE.txt)
