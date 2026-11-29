# Noto COLRv1 rendering prototype

A Garden GPU cell draws 🔮, 🇸🇪 and 🇪🇨 at 128 and 24 pixels per em. The
first capture clears the three panels. The second shows the same glyphs on
black, on white and as alpha. The panels are centered in the 1280 × 800
offscreen display. Check the second PNG against HarfBuzz after the cell
reports both sizes and exits zero.

Run from the repository root on a build Mac with HarfBuzz installed.

```sh
gmake
python3 -m venv _build/colrv1-venv
_build/colrv1-venv/bin/pip install fonttools==4.58.5 Pillow
gmake colrv1 COLRV1_PYTHON=_build/colrv1-venv/bin/python
./run.sh incognito=1 compositor=0 gpu=1 frames=2 \
  _build/tests/colrv1.g.bin _build/apps/gpu.bin
_build/colrv1-venv/bin/python tests/colrv1/check.py _build/frames/2.png
```

The optional target keeps the vector fixture out of the everyday source
graph and image. The checked-in font is a HarfBuzz 15.2.0 subset of the
pinned 2D Noto Color Emoji 2.057. To reproduce it, verify the original's
SHA-256 is `b8e25ea68db82f9e4d0aee921f4420be2be39887bd5c893a2ad98710531f9d0c`
and run the command below. The subset also retains other substitutions
reachable from these regional indicators. The prototype selects just the
three shaped base glyphs. All three have empty monochrome base outlines.
[Upstream font](https://github.com/googlefonts/noto-emoji/blob/99701e07d3d1fe1bdbcdb14964547f0fd592966f/2D/fonts/Noto-COLRv1.ttf) · [Font license](LICENSE)

```sh
hb-subset Noto-COLRv1.ttf --text='🔮🇸🇪🇪🇨' --output-file=tests/colrv1/Noto-subset.ttf
hb-shape --no-glyph-names tests/colrv1/Noto-subset.ttf '🔮🇸🇪🇪🇨'
# [4=0+1275|11=1+1275|7=3+1275]
_build/colrv1-venv/bin/python tests/colrv1/check.py _build/frames/2.png --font Noto-COLRv1.ttf
```

The host walks the selected graphs, resolves affine transforms, and records
glyph-local paint commands in order for each of 16 × 16 tiles. Each tile
includes the half-pixel footprint at the smallest size. An oversized
quadratic path is clipped into closed half-plane pieces until each fits
Garden's existing preparer. At draw time the shader sums their area coverage
before it applies the brush. Repeated geometry shares an atlas entry. A
stack holds the parent and backdrop while evaluating each isolated composite.

The cell prepares 1,335 pieces and uploads 605,184 bytes of curve atlas and
117,652 bytes of paint data for both sizes. It evaluates concentric radial
gradients, three-point linear gradients, source-in and soft-light in linear
sRGB and encodes each color panel for the SDR display. Full-face packaging,
general radial gradients, shaping, desktop integration and GUI frame-cost
measurements belong to the remaining Project 4 work.

The reference is an independent HarfBuzz/Cairo paint at four times the test
size. The checker supplies linearized 8-bit CPAL entries to Cairo, downsamples
premultiplied linear RGBA and encodes the final colors to sRGB. Bounds must
agree within one pixel. Mean alpha error over the union of the ink must be at
most 2 levels at 128 px/em and 5 at 24 px/em. The corresponding worst RGB
channel means must be at most 5 and 8 out of 255 on each background. Interior
probes and a separate comparison over Ecuador's coat of arms check gradient,
blend and emblem detail.
