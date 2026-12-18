# 2026-12-18, M4 and A9, icon artwork, bytes and first use

[Outline collections](../scene.md#outline-collections) ·
[Design boxes](../home.md#icons-as-outlines) ·
[Geometry control](icon-outlines.md) ·
[Raster generation](generated-ui-data.md) ·
[Acquisition](ui-icons.md)

**Take B, generation-time preparation, to the collection experiment.
Keep shipping the raster atlas.** The two outline paths drew identical
frames. B keeps the contour builder out of a client that only displays
icons. A saves 30,508 B in the shared asset, useful for a single program
or one which already builds paths. B saved 17,264 B per native client
here. Two such independent links recover its larger asset. With C the
difference was 6,304 B per link and it takes five. These thresholds
assume one shared catalog, no other use of the builder and this sample.
Recheck them with complete artwork and real clients.

Do not ship 36 single resources as a substitute for the atlas. They
required two extra partial presents in this test. Get the remaining
artwork, check small strokes with the designer and measure one bounded
collection before changing the generator or the kit.

## What the export covers

58 SVGs have the same 16 × 16 view box. 52 names occur in the stock 71.
41 are simple black fills and 36 of those match the stock names. Use
only these 36 in stock order for the comparison. No guessed aliases.

- Likely renames are `open-book` → `book-open` and `trash-wipe` → `trash`.
  [AppKit alpha](../../tools/icon-study/names.swift) differs from the
  corresponding 64 × 64 tile by 7.6 and 4.1 opaque pixels respectively.
  `trash-bin` differs from Trash by 538.1. Sum absolute differences after
  averaging 8 × 8 samples per pixel. Ask for confirmation in the design.
- The four other names are `archive`, `garden`, `give` and `trash-bin`.
  The other 17 missing stock names are `branch`, `breadcrumb`,
  `chevron-up-from`, `circle-filled`, `display`, `display-filled`, `fn`,
  `fork`, `pause`, `pill`, `pill-filled`, `power-off`, `reload`, `square`,
  `talk-filled`, `triangle` and `triangle-filled`.

Normalize the following 17 exports in the design file. Preserve frame
origins, stroke centering, caps, joins, winding and optical offsets.
Export closed monochrome fills with holes cut out. Keep each original
frame even where the ink occupies only part of it.

| Artwork | Design work |
|---|---|
| access-point, avatar, avatar-filled, finder, give | Check ink against the 16-unit rectangular clip. Intersect any escaping ink, then remove clip groups. |
| disk-drive, stop | Convert the circle and rounded rectangle primitives to paths. |
| folder-open, minus, person, plus | Expand strokes, convert the person's circle and union touching ink. |
| globe, volume, text | Resolve masks as boolean operations. Expand strokes in Globe and Volume first, including Globe's ellipse and lines. |
| arrow-north-east | Subtract the two light background patches so other backgrounds show through. |
| clear, progress-spinner | Both use angular gradients inside clipped foreign objects. Spinner also uses strokes and a mask. Supply deliberate single-ink variants or keep these separate. A silhouette loses the fade. |

## From filled paths to the painter

The [reader](../../tools/icon-study/paths.py) accepts only this pinned
export. Keep absolute M, H, V, L, C and Z, including contour direction.
Use the [same cubic subdivision](icon-outlines.md#input-and-check) with
a maximum deviation of 1/128 unit. No font, SVG parser in the app or
second implementation of band preparation.

- **A** stores one byte for move, line, quadratic, close or end of icon,
  with zero, one or two coordinate pairs as required. Each component is
  a signed little-endian 16-bit integer in 1/1024 units. Rounding moves
  each component by at most 1/2048 unit. On first icon use, decode all
  paths and call [outline.prepare](../../src/std/outline.g) in the client.
- **B** runs the [same G reader](../../tools/icon-study/compact.g) once
  [in Garden](../../tools/icon-study/export.g) during generation. Store
  a little-endian u32 byte count, four f32 padded bounds and the exact
  unpadded words for each icon. The 36 headers cost 720 B. A sequential
  pass suffices for both representations. The design box is common.
  Ship only B. Regenerate if the painter's prepared layout changes.
- **R** takes the corresponding tiles from the [landed runs](../../src/std/ui/icons.g)
  and decodes both inks with the same 16 columns, three rows per ink.
  **Stock** uses the entire five-row-per-ink image. Both display the
  same selection. Repacking changed ten pixels by one channel step at
  1.5×. The other three frames matched exactly.

For all 41 simple drawings, the float control reproduced the original
49,184 B of words (SHA-256 prefix `3ba92da4a977`) and all padded bounds.
Its commands took 25,834 B. Fixed coordinates took 13,930 B, produced
49,028 B of words and changed each bound component by at most 0.000461.
B for all 41 takes 49,848 B. Both need 68,608 B after individual row
padding. The exporter checks each rounded shape with `outline.valid`.

For Folder the returned rectangle is (−0.75, −0.25, 17.5, 16). To draw
at 64 units multiply all four values by four and add the design origin
to the position. The scene gets (x − 3, y − 1, 70, 64). A temporary
[kit edit](../../tools/icon-study/study.py) does this at node emission
where coordinates are floats. The layout still advances by 64. Each
resource uses today's Outline node and `paint.contour` at word zero.

## Complete client and assets

All sizes in bytes. The remote probe has the same text and artwork
placements on both compilers. Include instrumentation, slot declarations
and headers. All links have nine slots in the same order across compilers.
The selected catalog includes 143,388 B common to each case plus one
40 B row and the payload. Each native N7 link matched its LLD control.

| Input | Payload | Catalog | G to C | Native G | C + catalog | Native + catalog |
|---|---:|---:|---:|---:|---:|---:|
| Stock, 71 | 35,605 | 179,033 | 257,404 | 384,624 | 436,437 | 563,657 |
| R, 36 | 16,977 | 160,405 | 257,404 | 384,624 | 417,809 | 545,029 |
| A, 36 | 11,532 | 154,960 | 265,196 | 400,416 | 420,156 | 555,376 |
| B, 36 | 42,040 | 185,468 | 258,892 | 383,152 | 444,360 | 568,620 |

Each generated blob declaration is 69 B of G. Stock's whole generated
module takes 3,346 B including the 983 B enum line and decoder. The study
keeps the names in the checkout. A and B add no per-icon source.
Their handwritten readers take 857 and 295 B, plus a 984 B common
single-resource adapter. The test-only raster index translation is
included in the probe executables. No production module was replaced.
The scratch public catalog deliberately contains all alternatives.
The table charges each program for its own reachable selection only.
Additional distinct retained catalogs pay their full size again.

## Memory and upload

| One connection | Stock | R | A and B |
|---|---:|---:|---:|
| Resource gifts | 1 | 1 | 36 |
| Client Memory requested, B | 2,621,440 | 1,572,864 | 147,456 |
| Additional host snapshot requests, B | 0 | 0 | 147,456 |
| Verified and uploaded bytes | 2,621,440 | 1,572,864 | 58,368 |
| Queue writes | 3 | 2 | 36 |
| Texture setup and write traffic below, B | 2,621,976 | 1,573,312 | 71,328 |

A and B copy 41,320 B of words into zeroed Memory. Round each to
1,024 B rows for upload and to a page for allocation. The largest uses
3,604 B. Each raster gift shares the original Memory with the compositor
which retains it. The [host](../../src/std/scene/host.g) takes a private
snapshot of each outline before hash and band checks. [Sync](../../src/std/scene/store.g)
drops the snapshot after upload. The kit releases its sender handles
at final acknowledgement. These are cumulative requests. Peak live pages
were not measured. The scene still accounts the resource sizes and 36 slots.
Three such clients take 108 of 192 slots. Three complete sets of 71
would need 213.

In the C links, `llvm-nm --print-size` shows a 72 B asset queue for
raster and 2,312 B for outlines, plus 1,736 B of names and bounds for
outlines. A also reserves 21,504 B of reusable preparation scratch.
The unused 48 B image descriptor remains in the kit. There is no icon
resource, hash or upload on the opening text-only frame. The first use
pays for the set. Repeating the frame sends no additional resource.

The GPU receives one texture, view and bind group per resource. Count
96 + 32 + 144 command bytes for these and 80 + 8 bytes per [row
transfer command](../../src/std/wgpu/queue.g), including its frame.
The payload limit is 1,048,496 B, or 255 full raster rows per command.
Exclude shared batch framing, drawing, teardown, driver storage, stack,
common renderer state and allocator overhead. No RSS estimate.

## First use

Garden `91fd235f`, [usual M5 Max](README.md#the-usual-machine), macOS
27.2, 16 KiB host pages, Garden Linux 7.3.3 with 4 KiB pages, EL0,
no nesting, four vCPUs, 2 GiB, incognito store, 1280 × 800 memory
display at 60 Hz. The host was busy. Seven fresh boots of each client
per compiler, rotating the four variants by one each round, C then
native. 56 completed timing boots at 1× with frame dumping off.
Guest counter intervals in µs, median (minimum–maximum).

| Client | Expand or read | Hash at sender | Submit first icons | Through acknowledgement |
|---|---:|---:|---:|---:|
| C stock | 769 (510–891) | 905 (836–1,005) | 1,889 (1,548–1,979) | 16,633 (15,645–16,921) |
| C R | 382 (277–461) | 568 (512–631) | 1,094 (972–1,250) | 16,734 (15,425–17,457) |
| C A | 328 (312–342) | 26 (24–34) | 34,167 (32,684–34,844) | 49,960 (49,444–50,966) |
| C B | 4.4 (3.0–5.5) | 24 (23–24) | 33,487 (32,884–34,174) | 50,333 (49,355–50,934) |
| N7 stock | 994 (779–1,329) | 890 (822–916) | 2,340 (2,118–3,649) | 16,613 (15,846–17,164) |
| N7 R | 502 (358–690) | 522 (501–586) | 1,489 (1,289–1,716) | 16,481 (16,119–16,740) |
| N7 A | 1,669 (1,594–1,836) | 24 (22–25) | 32,940 (32,289–34,144) | 49,071 (48,597–50,384) |
| N7 B | 6.0 (5.5–6.7) | 23 (22–24) | 33,946 (33,037–34,363) | 50,123 (49,198–51,043) |

Expand measures raster writes or the sum of 36 record reads, including
preparation for A. B returns slices. Submission starts before the second
`ui.frame` and includes layout, object creation, mapping, copying, hashing,
sends and partial presents. Acknowledgement starts at the same point.
In a pilot, sending all 36 together failed at `sendresource` with 17
resources admitted. A [full queue](../mailbox.md) refuses a raw send.
The test flushes after 12 and 24. These waits took 30,156 (29,363–30,976)
µs for native A and 32,447 (31,515–33,047) for native B. A faster
decoder cannot recover two display ticks. On the unchanged third frame,
native submission took 68 (65–78) µs for A and 66 (63–73) for B.
The raster probe also translates test indices into checked enum values.

| Compositor with C client | Snapshot | Admission | Of which hash | Texture setup and upload |
|---|---:|---:|---:|---:|
| Stock | — | 921 (884–942) | 919 (883–941) | 715 (632–871) |
| R | — | 554 (498–766) | 552 (497–765) | 679 (514–887) |
| A | 292 (254–427) | 56 (50–74) | 25 (24–31) | 1,588 (832–1,858) |
| B | 299 (251–406) | 55 (53–61) | 25 (24–27) | 1,447 (851–2,058) |

The compositor and GPU service use C throughout. Snapshot includes
allocation, mapping and copying after mapping the incoming gift.
Admission times `store.admit`, including hash, resource lookup and
band validation. Upload times `paint.picture`, including queue waits,
through creation of the view and bind group. This is CPU submission
time. The 36 small transfers took longer at the median than the large
image. Client and compositor times overlap. Collection batching, GPU
completion time and interactive state transitions remain open.

## Screen comparison

See the side-by-side captures in the measurements PR. The top grid
uses 16-unit icons. The two rows beside Inter use both inks and include
odd logical origins for half-pixel placement at 1.5×. The last row uses
64 units, including a deliberate blue ink sample on the outline side.
The kit's raster selector can only choose black or white.

| Scale | Grid pixels below 128, stock / A | Changed pixels A vs float control | Maximum channel difference out of 255 |
|---|---:|---:|---:|
| 1× | 2,404 / 2,387 | 157 | 1 |
| 1.5× | 5,079 / 5,060 | 320 | 1 |
| 2× | 8,420 / 8,416 | 477 | 1 |
| 4× | 33,784 / 33,813 | 2,356 | 2 |

Count dark red-channel samples in the 36 grid design boxes on white
as a rough weight check. Compare the float control over the whole frame.
All four A and B PNG pairs matched byte for byte, including text. At
1.5× all four native clients matched their C counterparts. Each repeated
description also matched its first full frame.

At 1× the thin signature loop, table dividers and lock hole survive.
Bot has 8 fewer dark pixels and Circle 5 fewer. At 1.5× Copy falls
from 210 to 196. Check these with the designer. Keep Circle's optical
offset (center about 7.984, 8.112). The Folder beside Documents keeps
the inset bar. White-on-black holes stay open. At 2× and 4× the large
raster Folder corners and Signature loop show steps and blur that
the outlines avoid. No claim of identical raster and outline coverage.

## Reproduce

Use the pinned main revision above plus [the study tools](../../tools/icon-study/)
in a Mac checkout, Python 3.11+ with Pillow (12.3 here) and the usual
build dependencies. Supply the unmodified `g-icons` folder as `art`.
The reader hashes the 58 drawings in concept-name order. Each contributes
its UTF-8 concept name, a zero byte, the original SVG bytes and another
zero byte (SHA-256 prefix `d80c0af0beed`). Neither private input nor intermediate
geometry is in the repository. No supervisor fixture is required.

```sh
gmake -j8
swift tools/icon-study/names.swift "$art"
python3 -Bu tools/icon-study/study.py "$art"
```

Use a fresh checkout and run alone because Bedrock writes numbered
frames in `_build/frames`. The script copies source under `_build/art`,
uses the recorded app backend and stock linker tests, substitutes a
scratch catalog in a temporary loader archive and boots headless VMs.
Look under `_build/art/{stock,R,A,B,F}` for the 1280 × 800 captures.
F contains the original float control prepared in Garden. Filenames
give twice the scale. The raw run fields after the variant, half-step,
binary and upload bytes are nanoseconds in the order printed above
the script's summaries. To put unscaled crops together with ImageMagick,
run

```sh
for k in 2 3 4 8; do
  magick _build/art/stock/$k.png _build/art/A/$k.png \
    -crop "$((160*k))x$((100*k))+0+0" +repage +append _build/art/pair$k.png
done
```
