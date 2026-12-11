# Render the full Noto COLRv1 face

This test prepares every COLRv1 base glyph in the pinned 2D Noto Color Emoji
2.057 face, draws each by its original glyph ID in Garden on Metal, and checks
its pixels against a separate renderer. It includes national and subdivision
flags, ligatures, skin tones and glyphs that have no direct Unicode mapping.
The graphs reference 38,278 distinct outline glyph IDs.

## Run

On a Garden build Mac, install HarfBuzz and Cairo with pkg-config metadata
(tested with HarfBuzz 15.2 and Cairo 1.18), and put FontTools and Pillow in a
Python environment. From the repository root:

```sh
python3 -m venv _build/noto-venv
_build/noto-venv/bin/pip install fonttools==4.58.5 Pillow
gmake -j8
gmake -j8 noto COLRV1_PYTHON=_build/noto-venv/bin/python
_build/noto-venv/bin/python tests/noto/render.py
_build/noto-venv/bin/python tests/noto/check.py
```

Both scripts also accept zero-based page numbers, for example
`_build/noto-venv/bin/python tests/noto/render.py 95`. Each guest gets a private share, scratch disk and
offscreen display. Its console log and captured sheets are under
`_build/noto/page-*/`. From top to bottom each sheet shows the glyphs over
black, over white, and as alpha. The cell uploads a page once for both sizes.

## Font and page layout

Place the [original font](https://github.com/googlefonts/noto-emoji/blob/99701e07d3d1fe1bdbcdb14964547f0fd592966f/2D/fonts/Noto-COLRv1.ttf) at `_build/noto/Noto-COLRv1.ttf` for the host reference tools. It is 5,038,236
bytes. Its SHA-256 is
`b8e25ea68db82f9e4d0aee921f4420be2be39887bd5c893a2ad98710531f9d0c`.
The optional build checks the hash and writes its inventory, sorted glyph IDs
and page names to `_build/noto/pages/index.json`. The generated page files and test cells stay in the build directory. [Upstream revision](https://github.com/googlefonts/noto-emoji/blob/99701e07d3d1fe1bdbcdb14964547f0fd592966f/2D/fonts/Noto-COLRv1.ttf) · [Font license](../../tools/ui-assets/colr/LICENSE)

Each little-endian page starts with a 32-bit count, that many original glyph
IDs, and two byte lengths. The paint words and quadratic path words follow.
The compiler splits a page at 64 glyphs or 550 KiB. The pinned font produces
102 pages occupying 35,406,544 bytes, with the largest at 557,812 bytes.
`std.text.colr.open` reads the directory and `slot` resolves a glyph ID. An
absent ID returns `None`. The caller selects a face and shapes text before
looking up a color glyph. [Home text and editing](../../docs/home.md)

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
The page compiler above remains
an offline reference for the pinned face.

On a build Mac, use the Python environment from the Run section above.

```sh
_build/noto-venv/bin/python tests/noto/cache.py
```

The test supplies Noto and a separately constructed 2048-units-per-em font
whose glyph 37 is a green square. It renders glyph 37 from both faces at 20
and 40 px/em, reads back both frames, checks the distinct ink and verifies
that the second size performs no additional preparation or upload. It also
checks both faces stay cold when clipped, exercises LRU eviction and reload,
and prepares every Noto base glyph with the runtime compiler. The second face
includes identical squares with inferred and declared bounds, and the outline's
left side bearing differs from its xMin.
GPU readback checks its fractional edge at both zero and large scroll offsets,
shuffled and tied gradient stops, and clamping of paint alpha. Empty gradients
and radial gradients collapsed to a line preserve the solid backdrop. A visible unsupported
glyph keeps its cache slot under eviction pressure. A larger transformed
glyph crosses nine GPU tiles under a 1 MiB scratch cap.
The test compares full 32 px/em GPU readbacks of the crystal ball, Ecuador
flag and glyph 3766 with HarfBuzz/Cairo, covering gradients, isolated
composites and the largest split outline (13,667 points).

```mermaid
flowchart LR
    F["COLR, CPAL and glyf"] --> P["Page of glyph IDs, paints and curves"]
    P --> A["Prepared quadratic atlas"]
    P --> B["Brushes and ordered paint commands"]
    A --> S["GPU outline coverage and isolated composites"]
    B --> S
    S --> D["Resolve color and alpha"]
```

Repeated brushes, masks and commands share space within a page. Oversized
outlines are split into closed pieces that preserve winding. A glyph's
8 × 8 tile directory narrows the paint list while preserving the order and
isolation of composites. The shader integrates the composed color over a
4 × 4 subpixel grid so adjacent or coincident layer edges agree. The
original clip boxes extend from −128 to 1376 horizontally and −416 to 1024
vertically, in units of 1/1024 em. Both panels and reference leave room for
that ink.

The test keeps one page resident and uses 1 MiB of atlas preparation scratch.
The largest uploaded atlas is 656,384 bytes and the largest paint buffer is
164,476 bytes. Warm frame cost under changing workloads is a separate Project 4 acceptance item.

## Pixel acceptance

HarfBuzz independently enumerates the color glyphs in the original font.
For each ID it walks the original paint graph and supplies the transformed
TrueType outlines to Cairo. The reference paints onto a floating-point
linear-sRGB surface at four times the test size. It supplies premultiplied
color ramps to Cairo, downsamples before encoding to sRGB, and returns three
planes. This preserves transparent gradient colors and translucent dark
fills in the comparison. [OpenType color interpolation](https://learn.microsoft.com/en-us/typography/opentype/spec/cpal#interpolation-of-colors)

The checker matches the HarfBuzz glyph list against the page inventory. Before
drawing, each cell looks up every inventory ID in its packed page and checks
its slot.

All 4,012 IDs must appear exactly once at each size. Ink bounds may differ by
one pixel. Mean alpha error must be at most 5/255 at 32 px/em and 2/255 at
128 px/em. Each mean RGB channel error must stay within 2/255 on both
backgrounds at both sizes. The checker also averages absolute channel errors
in squares 1/16 em across, so small interior details such as a keycap digit
count. The worst square must stay within 12/255 at UI size and 8/255 when
enlarged. The whole-glyph means use the union of the glyph and reference ink.
The checker also checks the clear background outside it. Per-glyph results are written to
`errors.json` beside each page's captures.
