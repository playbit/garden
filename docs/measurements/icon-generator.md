# 2026-12-18, M4 and A9, generating outline collections

[Artwork review](../home.md#icons-as-outlines) ·
[Generator](../../tools/ui-assets/README.md#outline-collections) ·
[Texture format](../scene.md#outline-collections)

Keep the stock atlas until the artwork decisions and the scene and kit
changes land. The generator can already produce a complete collection
for an explicitly ordered set of normalized drawings. The review set
has its **own indices**. Never install it under the stock enum.

## What Home would lose

Of 71 stock names, 52 occur in the 58-file [design export](icon-art.md#what-the-export-covers).
Only 36 match by name and pass the fill reader. Of the 42 names referenced
by Home, 20 still need work.

| Status | Home | Other stock names |
|---|---|---|
| Ready (22 + 14) | session, play, drop-down, chevron-down, chevron-up, chevron-right, chevron-left, folder, file, table-1d, table-2d, rename, copy, checkmark, cross, pencil-line, lock, window, things, things-filled, binary, circle | placeholder, upgrade, pop-up, chevron-down-into, folder-filled, table-grid, text-cursor, signature, exit-east, exit-north, talk, bot, cable-plug, ••• |
| Normalize (8 + 8) | volume, disk-drive, stop, folder-open, plus, minus, finder, arrow-north-east | person, avatar, avatar-filled, progress-spinner, globe, text, clear, access-point |
| Confirm names (2 + 0) | book-open, trash | |
| Missing (10 + 7) | pause, circle-filled, breadcrumb, pill, fn, display, display-filled, power-off, branch, reload | chevron-up-from, fork, talk-filled, triangle, triangle-filled, square, pill-filled |

1. Confirm whether to rename the drawings `open-book` to `book-open`
   and `trash-wipe` to `trash` in the design. Compare the two bins on
   the sheet. Keep `trash-bin`, `archive`, `garden` and `give` out unless
   explicitly requested. Give also needs its clip resolved.
2. Supply the ten missing Home drawings. Decide which of the 29 other
   stock names to retain, including seven without exports. Lack of a
   named Home reference alone is insufficient evidence to delete one.
3. [Normalize the drawings](icon-art.md#what-the-export-covers) in their
   original boxes. Resolve clips, masks, strokes, primitives and the
   ArrowNorthEast knockout. Decide on a single-ink Clear and whether
   the fading spinner belongs in a separate control.

At `d7e5ef7cc`, 48 reachable functions in `sys.home.main` directly
name variants, including functions returning icons. I repeated the audit
on main `6bf07c37e`. The Sketch version controls bring that to 50
functions with the same 42 variants. This counts
possible uses, including the Finder default in `files.symbol`. It
doesn't measure which branches a session took. The toolbar needs Pause,
Stop and BookOpen. The log view uses Trash. The sidebar needs both
displays, CircleFilled and PowerOff. Look uses Breadcrumb for focus,
Fn for functions and Pill for persistent data. Files uses Reload and
draws 32-unit icons. Branch occurs in revision, program and source
views. Other in-tree named users add no names. The asset test can
enumerate all 71 by index.

## Stored bytes

| Set in order | N | Directory | Shape data | Zero tail | Whole texture | Generated G | Texture SHA-256 prefix |
|---|---:|---:|---:|---:|---:|---:|---|
| Folder | 1 | 0 | 1,052 | 996 | 2,048 | 334 | `83e513d7849b` |
| Exact fills in stock order | 36 | 148 | 41,476 | 360 | 41,984 | 3,446 | `7ec4c0e820db` |
| All supported exports in name order | 41 | 168 | 49,184 | 824 | 50,176 | 3,886 | `1bcf491bbf35` |

The G column counts source bytes separately from the blob. Each additional
public catalog entry costs 40 bytes plus its texture. The 36 matching
raster tiles cost 16,977 bytes of runs. The current complete atlas costs
35,605 bytes of runs. These samples cannot predict the final set's size.

## Reproduce

Use the [same export](icon-art.md) as the earlier float control.
After `gmake`, set `ART` to the directory containing the original
`concept=*.svg` files. The following review step explicitly selects
the two incomplete sets under `_build`. The generator itself fails on
any missing or unsupported entry in its input list.

```sh
python3 -B - "$ART" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, 'tools/icon-study')
from paths import read
stock, common, shapes, control = read(Path(sys.argv[1]))
for key, names in [('review', common), ('full', sorted(shapes)), ('single', ['folder'])]:
    Path('_build/' + key + '.txt').write_text(''.join(n + '\n' for n in names))
PY
for set in review full single; do
  python3 -B tools/ui-assets/outlines.py "$ART" "_build/$set.txt" "_build/$set"
done
```

For coverage, take the function names from `_build/lang check src sys.home.main`.
For each numbered variant in `src/std/ui/icons.g`, intersect them with
the definitions listed by `_build/lang find src std.ui.icons.BookOpen --refs`
using that variant. Join by index with `tools/ui-assets/icons.txt`. Compare
the first field with the export and the lists above.

Compare the texture and G files from a second run byte for byte. For
sets of two or more, read offsets as u32. Remove the first 168 bytes
and final 824 bytes of the 41-shape texture to recover the [original
control](icon-outlines.md)'s 49,184 bytes of words (SHA-256 prefix
`3ba92da4a977`). Compare the 36 shapes and Folder individually by
name against those slices. All matched the earlier float control,
including the padded bounds. The 36-shape directory starts with 37
and ends with 10,406. The 41-shape values are 42 and 12,338.

**Single drawing, [updated framing](../scene.md#outline-collections).**
On `cde90c6c2` Folder starts with its first band header (65,027) at
word zero. To check the existing sender independently, transcribe the
moves, lines, quadratics and closes of [magnifier](../../src/std/ui/vector.g)
as one SVG path. Generate it alone. In a remote G client compare
`sha256 GEOMETRY` with the resource hash returned by `std.ui.vector.send`
on the original magnifier and compare all four bounds. Both matched.
In a scratch copy of the sender also compare every byte in `data[0..size]`
before it sends the resource. All 1,024 bytes matched, including padding.
The 1,024-byte image had SHA-256 prefix `dfc70c38e9b4`. The 36- and
41-drawing pairs remained byte-identical after this change.

## Visual check

Garden `d7e5ef7cc`, [usual M5 Max](README.md#the-usual-machine), macOS
27.2, 16 KiB pages, Garden Linux 7.3.3 with 4 KiB pages, four vCPUs,
2 GiB, EL0, no nesting. Use the memory display at 1280 × 800 and the
[earlier capture procedure](icon-art.md) in a scratch source tree.
Give a remote client the generated G source and add the matching blob to
its test catalog. For each index, read the two adjacent offsets, multiply
by four, copy just that slice into a zeroed row-rounded resource and send
with the existing single-outline path. Apply the generated bounds to
the design origin. This checks generator output independently of scene
collection support. It makes no claim about collection admission or cost.

Render three rows of 12 in the review order, 16-unit boxes with pitch
(26, 18), starting at (7, 7) in black on white and (7, 99) in white on
black. Place Bot, Circle, Copy and Signature at 32 units below each grid,
at x = 7 + 40i, y = 61 or 153, with an extra (0.375, 0.125) on both
clients. Use Folder and Checkmark at 16 beside Files and Done. Capture
the same scene again after acknowledgement. Compare against the actual
atlas by original index, with identical logical origins. The compositor
snaps image boxes and passes fractional origins to the contour painter.

Count pixels with red below 128 on white and at least 128 on black
in the 36 grid boxes per ink, rounding the device origin to nearest
integer with ties to even. Each cell gives raster / outline. This is
a threshold check for lost ink. Edge coverage and perceived weight
need visual review.

| Scale | Black | White |
|---|---:|---:|
| 1× | 2,404 / 2,387 | 1,837 / 1,836 |
| 1.5× | 5,078 / 4,660 | 4,387 / 4,406 |
| 2× | 8,420 / 8,416 | 8,364 / 8,378 |
| 4× | 33,784 / 33,814 | 33,784 / 33,725 |

No empty tile and no changed repeat frame. At 1× the table dividers,
lock opening, Signature loop and Bot eyes remain visible. At 1.5×
review the lighter black strokes at half-pixel origins, especially
Copy. At 32 units its black pixel count falls from 784 to 698 while
white rises from 667 to 698. Keep Circle's optical offset. Enlarged
outlines have smoother curved edges. Do a final review on the approved
set before switching the kit.
