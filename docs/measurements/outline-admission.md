# 2026-12-18, M4, singleton outline encoding and admission

The revised host reads the original writer’s single drawing at word
zero. One of the 41 study drawings took an extra texture row in the
two-word control. All 41 individual resources together took 68,608 bytes
with the original framing and 69,632 with the control. All three
collection readers used 50,176 bytes for the indexed set.

## Controls

Use the [usual M5 Max Garden VM](README.md#the-usual-machine), macOS
27.2, 16 KiB Mac pages, Linux 7.3.3, 4 KiB guest pages, four vCPUs and 2
GiB. Boot incognito with EL0 cells and no nesting.

Hold the rest of the tree at `8038a50fe`. Build the following variants
from scratch copies of `src` with the same G compiler and application
backend. Vary only `std.outline`, `std.scene`, its host and store, and
`std.ui.vector`. Keep the control out of the shipping reader.

| Variant | Source | Single drawing | How a put gets the count |
| --- | --- | --- | --- |
| Original | `1bd626953` | First band at word 0 | Only index 0 |
| Two-word control | [`2212d0128`](https://github.com/playbit/garden/commit/2212d012832b252a0ddcf4dbfa8e6537a708c098) | `[2, end]` then the bands | First offset minus one |
| Merged | `8038a50fe` | First band at word 0 | Test for zero start, otherwise subtract one |
| Revised | This change | First band at word 0 | Read verified count |

## Bytes and pixels

Check the SHA-256 of the prepared magnifier against the digest returned
by `ui.vector.send`, then compare the padded bytes across builds. The
171 words occupy 684 bytes. The first word is 43,522. The original,
merged and revised writers gave identical 1,024-byte images, including
340 bytes of padding. The control starts with `[2, 173]` followed by the
same 684 bytes and 332 bytes of padding. It changes the hash even when
it does not add a row.

For the [41 prepared drawings](outline-collections.md), round each slice
to 1,024 bytes with and without the eight-byte prefix. Only the 255-word
drawing crossed a row boundary. Its 1,020 bytes fit in one row. The
control needed 1,028 bytes before rounding. The packed set uses 49,184
bytes of geometry, 168 bytes of directory and 824 bytes of zeros. The
extra end offset is used only for validation.

Run the preserved pre-merge UI assets client and the client carrying the
41 original, individually padded drawings on the original and revised
hosts. Run the two-word writer on its matching control host. Also draw
the 41-shape collection on all three collection hosts. Compare the first
64 bits of SHA-256 reported by Bedrock for each complete offscreen 1280
× 800 frame at seven scales, 1× through 4× in half steps. Both the UI
assets window and the grid in two inks matched their respective
originals at every scale. Rebuilding the original, merged and revised UI
assets clients with the same toolchain gave identical binaries.

## Implementation cost

| Variant | Compositor binary (bytes) | UI assets client (bytes) | Source lines |
| --- | --- | --- | --- |
| Original | 893,532 | 302,300 | 3,364 |
| Two-word control | 901,228 | 302,492 | 3,401 |
| Merged | 901,516 | 302,300 | 3,410 |
| Revised | 901,244 | 302,300 | 3,409 |

Count the complete flat application binaries and physical lines,
including comments, across `std/outline.g`, `std/scene/store.g` and
`std/ui/vector.g`. The revised design has eight more lines than the
control across those files. It preserves the vector sender and moves the
choice of framing entirely into admission. Both cases now leave one
start per drawing and a count. A put compares the index once.

The count sits at byte 4 in unused alignment space. Clang reported the
same AArch64 sizes for all four builds. The entry takes 272 bytes, the
placed row 592, the wire descriptor 56 and the node 192. The existing
8,192-byte metadata area per resource holds 4 bytes of starts for a
singleton and at most 1,024 for a collection. There is no separate
allocation or texture for the directory.

## Admission and node updates

Interleave five boots per variant. In a scratch cell, admit and release
a prebuilt resource once to warm up. Then time 50,000 magnifier or 1,000
collection admission and release pairs, including SHA-256, geometry
checks, metadata setup and `unsend`. Admit once more outside the timer.
Time 100,000 `store.put` calls on one 16-unit node, cycling its index
through all drawings. Report the median and range of the five per-boot
means from the 24 MHz counter.

| Host | Magnifier admission (µs) | Magnifier put (ns) | Collection admission (µs) | Indexed put (ns) |
| --- | --- | --- | --- | --- |
| Original | 1.07 (0.96–1.18) | 209.06 (187.66–240.78) | — | — |
| Two-word control | 1.42 (1.34–1.50) | 198.86 (159.68–217.10) | 54.61 (49.91–59.55) | 165.19 (161.63–190.81) |
| Merged | 1.06 (1.01–1.18) | 195.53 (181.58–201.92) | 55.70 (52.71–56.15) | 174.97 (163.43–190.23) |
| Revised | 1.05 (0.97–1.09) | 180.29 (165.01–237.40) | 50.83 (49.94–59.87) | 178.28 (162.31–186.02) |

These are store calls on already mapped bytes. They exclude channel
traffic, private copying and drawing. The put ranges overlap. The reason
to keep the count is to confine framing to admission. For frame and
upload costs see [the scene measurements](scene-collections.md).
