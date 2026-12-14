# Render the full Noto COLRv1 face

This test prepares every COLRv1 base glyph in the pinned 2D Noto Color Emoji
2.057 face, draws each by its original glyph ID in Garden on Metal, and checks
its pixels against a separate renderer. It includes national and subdivision
flags, ligatures, skin tones and glyphs that have no direct Unicode mapping.
The graphs reference 38,278 distinct outline glyph IDs.

## Run

Use a Garden build Mac with HarfBuzz and Cairo available through pkg-config
(tested with HarfBuzz 15.2 and Cairo 1.18). Place the
[original font](https://github.com/googlefonts/noto-emoji/blob/99701e07d3d1fe1bdbcdb14964547f0fd592966f/2D/fonts/Noto-COLRv1.ttf)
at `_build/noto/Noto-COLRv1.ttf`. The file is 5,038,236 bytes and its
SHA-256 is `b8e25ea68db82f9e4d0aee921f4420be2be39887bd5c893a2ad98710531f9d0c`.
[Font license](../../tools/ui-assets/colr/LICENSE)

Run from the repository root.

```sh
python3 -m venv _build/noto-venv
_build/noto-venv/bin/pip install fonttools==4.58.5 Pillow
gmake -j8
gmake -j8 noto
_build/noto-venv/bin/python tests/noto/render.py
_build/noto-venv/bin/python tests/noto/check.py
_build/noto-venv/bin/python tests/noto/cache.py
```

The optional target builds the HarfBuzz/Cairo reference, one Garden cell
and an [offline font origin](../../docs/running.md#installed-ranges-with-an-offline-origin).
The cell checks the installed font hash and submits placements to
`std.paint.emoji.run` for glyph IDs 13 through 4024. Each glyph is drawn
at 128 and 32 px/em in succession. The cell checks that each pair costs
one preparation and one upload.

```mermaid
flowchart LR
    F["Installed Noto face"] --> G["Runtime cache and painter"]
    G --> T["Linear Display P3 texture"]
    T --> D["Display over black, over white and as alpha"]
    F --> H["HarfBuzz and Cairo"]
    D --> C["Compare each glyph at both sizes"]
    H --> C
```

The guest runs with a private share and disk. Each sheet holds up to six
glyphs with the larger size above the smaller one in each of three panels.
The panels come from the same premultiplied pixels. The test shader only
converts the colors for comparison and extracts alpha. Find the console
in `_build/noto/guest.log` and the captured sheets in `_build/noto/sheets/`.

## Runtime cache

The desktop accepts static TrueType COLRv1 faces through the scene resource
channel. For stock Noto Color Emoji the painter maps the installed range
at first use. On a visible glyph miss the desktop reads the
face’s original COLR and CPAL tables, transforms its quadratic outlines,
prepares ordered paints and uploads that glyph. The volatile GPU cache is
shared by content hash and glyph ID, holds up to 64 glyphs and evicts the
least recently used entries to stay within 8 MiB of texture and paint bytes.
Point size and display scale are applied at draw time. This implementation
uses the default instance and first palette. The supported paint graphs
cover the pinned Noto face: quadratic outlines, solid fills, PAD linear
gradients and zero-start-radius radial gradients with an enclosing outer
circle, affine transforms, layers and the SRC_OVER, SRC_IN and SOFT_LIGHT
composites. A glyph outside that profile is reported on a cache miss.

Run `cache.py` after `gmake noto` for the two-font and synthetic paint checks.

The test supplies Noto and a separately constructed 2048-units-per-em font
whose glyph 37 is a green square. It renders glyph 37 from both faces at 20
and 40 px/em, reads back both frames, checks the distinct ink and verifies
that the second size performs no additional preparation or upload. It also
checks both faces stay cold when clipped and exercises LRU eviction and
reload. The second face includes identical squares with inferred and declared
bounds. The outline’s left side bearing differs from its xMin.
GPU readback checks its fractional edge at both zero and large scroll offsets,
shuffled and tied gradient stops, and clamping of paint alpha. Empty gradients
and radial gradients collapsed to a line preserve the solid backdrop. A visible unsupported
glyph keeps its cache slot under eviction pressure. A larger transformed
glyph crosses nine GPU tiles under a 1 MiB scratch cap.

## Pixel acceptance

HarfBuzz independently enumerates the color glyphs in the original font.
For each ID it walks the original paint graph and supplies the transformed
TrueType outlines to Cairo. The reference paints onto a floating-point
linear-sRGB surface at four times the test size. It supplies premultiplied
color ramps to Cairo, downsamples before encoding to sRGB, and returns three
planes. This preserves transparent gradient colors and translucent dark
fills in the comparison. [OpenType color interpolation](https://learn.microsoft.com/en-us/typography/opentype/spec/cpal#interpolation-of-colors)

The checker requires the complete ordered HarfBuzz base glyph list. It
checks the crystal ball (1743), Sweden (3966) and Ecuador (3830) for an
opaque interior and a clear corner at both sizes. At 128 px/em, samples
across the crystal ball gradients, flag shading and crest must match to
8/255 per channel on both backgrounds. The mean error in each channel
over Ecuador’s coat of arms must stay within 7/255. The full comparison
also covers glyph 3766, the largest split outline (13,667 points).

All 4,012 IDs must appear exactly once at each size. Ink bounds may differ by
one pixel. Mean alpha error must be at most 5/255 at 32 px/em and 2/255 at
128 px/em. Each mean RGB channel error must stay within 2/255 on both
backgrounds at both sizes. The checker also averages absolute channel errors
in squares 1/16 em across, so small interior details such as a keycap digit
count. The worst square must stay within 12/255 at UI size and 8/255 when
enlarged. The whole-glyph means use the union of the glyph and reference ink.
The alpha panel must be grayscale and the background outside the ink
must be clear. Per-glyph results go to `_build/noto/errors.json`.
