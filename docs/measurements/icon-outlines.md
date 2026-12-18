# 2026-12-18, M4, prepared icon geometry in bytes

Two guest runs on the [usual M5 Max](README.md#the-usual-machine),
macOS 27.2, 16 KiB host pages, Garden Linux 7.3.3 with 4 KiB pages,
four vCPUs, 2 GiB, EL0 without nesting. The initial run on `a511294d`
and the replay on `12f8ccf4` gave the same per-shape counts in incognito
VMs. They measured geometry only.

| Workload | Bytes |
|---|---:|
| Checkmark | 296 |
| Folder | 1,052 |
| Copy | 3,624 |
| All 41 shapes, consecutive words | 49,184 |
| Same shapes, each rounded to a 1,024-byte texture row | 68,608 |

The packed count excludes a directory, logical and ink bounds and the
last row's padding. Rounding once gives 50,176 bytes. No collection was
admitted or drawn. These counts say nothing about rendering quality,
timing or resident memory. The [35,605-byte raster input](generated-ui-data.md)
and [2.5 MiB expanded image](ui-icons.md) cover a different set of 71.

## Input and check

The local design export contained 58 SVGs with a 16×16 view box. Of
those, 52 names matched the current set. Take the 41 files whose direct
children are all black filled paths with no stroke. Only 36 of those
names match. The export is outside the repository. SHA-256 of the 41
files concatenated in ascending concept name order was
`1f711bc3441ac6ab1b0685fff07b0fe5a5cabe0a614721c3e766447c1a54ca34`.

Keep moves, lines and closes. For cubic points A, B, C, D, split at
the midpoint until `|A − 3B + 3C − D| / (12√3) ≤ 1/128` design unit.
Use quadratic control `(3(B + C) − A − D) / 4`. Emit coordinates to
eight decimal places as G calls building a [path](../../src/std/outline.g).

For each path prepare once at word zero and check `outline.valid` on
the result rounded to a row. Prepare again at the previous shape's
end in one buffer. Compare every used byte with the separate result
and advance by the exact word count. All 41 matched. This tests
relative addressing within each shape. [Collection admission](../scene.md#outline-collections)
still needs its own bounds and lifetime tests.
