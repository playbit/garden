# 2026-12-18, M4 retained nodes and frozen frames, bytes and frame costs

**Delete the explicit initializers on the node and style globals first.**
This [two-line change](../../tools/scene-payload/zero.patch) saved
23.30 MiB of resident pages on Home’s third frame. It leaves the
106 MiB startup grant and all operations alone. Most of the saving is
the six unused scenes. In the all-text capacity test it saved only 441 pages.

**If the goal is a smaller fixed layout, choose direct.** Keep compact
tags and inks. Use the existing node kind to interpret a separate,
implicitly zeroed 256-byte slot as a packet or two typed crop rectangles.
Delete Style, its separate presence flag, eager clears and the crop
array. This saves 1,344 KiB linked and drops the standalone grant by
2 MiB. On Home it saved only 248 more pages than the two-line change
and crossed no grant boundary. I would defer it until that difference
matters. Keep inline snapshots for now. Avoid adding a packing pass,
an allocator or a new failure point at scene attachment.

This is the [node payload experiment](../scene.md#node-payloads) from
[#525](https://github.com/playbit/garden/pull/525). All variants use the
same [records](../../src/std/scene.g), kit, resources and capacities.
The [prototypes](../../tools/scene-payload/) apply only to copies of the
source tree. The [earlier ink experiment](scene-ink.md) removed source
overrides. Here the full 64-byte state record still works.

## Which bytes can share a home?

| Layout | Retained record | Extra per id | Change for 28,672 ids |
|---|---:|---:|---:|
| base | 920 | 64 | — |
| mask, separate inks and crops | 920 | 48 | −448 KiB |
| typed, G enum in node | 928 | 16 | −1,120 KiB |
| split, separate slot selected by existing kind | 664 | 256 + 16 | −1,344 KiB |
| arena, packets with display lists | 664 | 48 + variable | +576 KiB including scratch |

AArch64 Clang layout and linked symbols agree. The 192-byte wire node
starts at zero. List and texture metadata take 32 bytes, lifetime eight,
three indices six. Four single-byte flags end at 242, leaving two bytes
before the previous look at 244. Moving `ended` to 240 lets a u16 at
242 replace `styled`. Three poses start at 248, five 40-byte tracks at
464 and text at 664. Each old 32-byte Style held a u32, four bytes of
padding, a u64 and four f32s. Two two-bit masks suffice. Removing the
field words and gaps saves 16 bytes per node. Removing the rectangle
array saves another 32. The G enum costs eight back, one tag and three
alignment bytes before its 256-byte union and four tail bytes for the
eight-aligned record.

A glyph can use every packet byte and still need **both** inks. A box
can have a hover ink and a press crop, even though a single state cannot
set both. Keep both tags on same-kind puts. Pick press before hover,
then check colour eligibility or validate the source against the current
image. A dormant press can mask hover. A zero ink can be present. Clearing
a state removes its tag even while held. No need to erase two value slots
in `unstyle`. Kind change, deletion and reuse clear the tags. The existing
motion path samples the old look before any write. The split layout uses
ordinary checked G store and decode for the two rectangles at offsets
0 and 16. A glyph put installs the entire validated, zero-padded copy.
No slot borrows the sender's ring.

## Two different lifetimes

```mermaid
flowchart LR
    G[Glyph 17] -->|12 placement bytes and 4 text bytes| S[Retained slot 17]
    S -->|Freeze 16 bytes| A[Frame A]
    B[Box replaces glyph 17] -->|Press crop| S
    S -->|Resolved image source| F[Frame B]
    A -->|Original text| I[Inspector and selection]
```

[Canvas draws](../../src/std/scene/store.g) already check the live
node's lifetime. Text has to survive a changed or deleted node. An id,
lifetime or pointer into a packable list cannot supply the old bytes.
An image state needs no extra snapshot space because the row already
holds the resolved source.

The frame variant starts from split. It appends packet bytes once, in
walk order, to a separate 7 MiB array per frame. The outline index
doubles as a glyph byte offset. Reset one cursor on open. Selection and
drawing read that frame, and inspection recreates the 504-byte record
(240-byte prefix, zero-padded packet, incarnation). A maximum frame
can have 28,672 packets and 48 extra scrollbar rows without text.

| Object, bytes | Inline | Packed frame |
|---|---:|---:|
| Placed | 592 | 336 |
| Frame | 17,015,408 | 17,003,128 |
| Host snapshot | 17,015,616 | 17,003,336 |
| Both host snapshots | 34,031,232 | 34,006,672 |

Per placement the destination holds 592 × rows bytes inline or
336 × rows plus the sum of text sizes packed. This counts initialized
row and packet bytes, excluding headers, temporary traffic and inspection.
Two snapshots double the footprint, only one is written per composition.
For 4,096 boxes this is 2,424,832 → 1,376,256 bytes. For 4,096 short
64-byte packets it is 2,424,832 → 1,638,400. At 28,672 full packets it
is 16,973,824 either way. Only 24,560 bytes disappear from the link.

## Reusing list storage

Four canvases with 1,365 boxes apiece use 1,048,320 bytes and leave
4,092 ids for 1,047,552 bytes of text. Sharing the existing 1.25 MiB
would change admission. The arena variant grows the seven list regions
by 1 MiB each to replace exactly 7 MiB of inline packets. Glyphs reuse
the canvas offset and the record length. Same-size or shorter replacements
fit in place. Larger packets append. Compaction moves both kinds while
only lists count against the list limit. The existing 256 KiB slack
still fits a maximum append. Packing scratch doubles to 2 MiB, so even
with the mask this **adds** 576 KiB. Now a packet can force two copies
of nearly 2 MiB, including unrelated lists. A general allocator would
also need space for fragmentation or a way to pack. Keep list storage
independent.

## Measurements

Apple M5 Max, macOS 27.2, 16 KiB host pages. Virtualization.framework,
four vCPUs, 2 GiB, Garden Linux 7.3.3, 4 KiB pages, EL0, nesting off.
Disposable boots on a shared machine. Base is `8038a50fe`. GNU make,
the same G compiler and Clang with the repository's -O2 and -Werror.

### Linked bytes and initial grants

In addition to the layouts above I varied initialization. **zero** changes
only the two globals on main to implicit zero. **cold** is mask with the
node initializer removed, **direct** does the same for split. All compact
state arrays and the separate packet slots are implicitly zero throughout.
**lazy** and **grow** replace the counted node buffer in mask and split
respectively with G’s `buffer Node`. This retains `make` and the limit of
seven scenes. It grows the table one scene at a time up to the highest
slot, never shrinking. It uses a G data stack, with growth subject to
RAM being available later. No custom allocator.

Each cell below gives ELF .text bytes, .bss bytes and initial MiB,
in that order. The [linker](../../cell/cell.ld) includes a 512 KiB pool
floor and rounds up to 2 MiB. I read the block count at binary byte 8.

| Layout | Compositor | Home | Grouped ink |
|---|---:|---:|---:|
| base | 830336 / 95850416 / 94 | 2047256 / 107728176 / 106 | 246176 / 84582192 / 82 |
| zero | 830292 / 95850416 / 94 | 2047212 / 107728176 / 106 | 246132 / 84582192 / 82 |
| mask | 830028 / 95391664 / 94 | 2047392 / 107269424 / 106 | 245860 / 84123440 / 82 |
| cold | 830004 / 95391664 / 94 | 2047368 / 107269424 / 106 | 245836 / 84123440 / 82 |
| typed | 831020 / 94703536 / 92 | 2048384 / 106581296 / 106 | 246660 / 83435312 / 82 |
| split | 830316 / 94474160 / 92 | 2047676 / 106351920 / 106 | 246232 / 83205936 / 82 |
| direct | 830292 / 94474160 / 92 | 2047652 / 106351920 / 106 | 246208 / 83205936 / 82 |
| arena | 830540 / 96440240 / 94 | 2047904 / 108318000 / 106 | 246740 / 85172016 / 84 |
| frame | 829928 / 94449584 / 92 | 2047516 / 106327344 / 106 | 246568 / 83181376 / 82 |
| lazy | 830760 / 69013424 / 68 | 2049636 / 80891280 / 80 | 246836 / 57745200 / 56 |
| grow | 831240 / 75435952 / 74 | 2050108 / 87313808 / 86 | 247436 / 64167728 / 64 |

### Resident guest pages

G emits `memset` for the explicitly initialized buffers. Base clears
26,378,248 node bytes and 1,835,008 style bytes. Zero leaves the same
initial values in demand-zero storage. The buffer starts empty either way.
`make` appends valid Group records before use. No active record or
receipt of a new state depends on a startup clear.

A separate [diagnostic image](../../tools/scene-payload/pages.patch)
counts 4 KiB pages with Linux mincore via `room_shared_absent` at the
matching console writes under the lock. It counts RAM backing after block
zero through the current grant, including growth and excluding the boot
block and separate objects. One boot per binary, cumulative footprint
after each case, including deletes. These are resident pages at a point,
not peak RSS or the number of memory accesses. The last column is a
separate boot of [scene_ink](../../tools/scene-ink/scene_ink.g).

In [scene_payload](../../tools/scene-payload/scene_payload.g) the first
case uses 32 boxes, then one full scene of boxes, half glyphs and all
glyphs, then seven full scenes of boxes, 70% glyphs and all glyphs.
Short runs contain a 12-byte placement and 52 said bytes. The last case
uses all 256 bytes in every slot. Each case also replaces the first node
10,000 times alternating a box and a packet. Scenes are built in descending
id order and deleted in ascending order so sibling searches stay short.

| Layout | 32 | 4k boxes | 4k mixed | 4k text | 28k boxes | 28k mixed | 28k full text | Ink |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| base | 6902 | 8078 | 8078 | 8078 | 15187 | 15187 | 15187 | 8998 |
| zero | 941 | 2117 | 2117 | 2117 | 14746 | 14746 | 14746 | 3047 |
| mask | 6454 | 7630 | 7630 | 7630 | 14739 | 14739 | 14739 | 8554 |
| cold | 941 | 2117 | 2117 | 2117 | 14746 | 14746 | 14746 | 3035 |
| typed | 6510 | 7686 | 7686 | 7686 | 14795 | 14795 | 14795 | 8610 |
| split | 4663 | 5839 | 5967 | 6095 | 13204 | 14283 | 14740 | 6762 |
| direct | 686 | 1862 | 1990 | 2118 | 13211 | 14290 | 14747 | 2779 |
| arena | 4682 | 5877 | 5987 | 6129 | 13258 | 13651 | 15471 | 6762 |
| frame | 4659 | 5327 | 5521 | 5713 | 9750 | 11327 | 14740 | 6637 |
| lazy | 944 | 2120 | 2120 | 2120 | 14760 | 14760 | 14760 | 3037 |
| grow | 689 | 1865 | 1993 | 2121 | 13222 | 14301 | 14758 | 2781 |

On the grouped boxes, zero saves 5,951 pages (23.25 MiB). Cold adds
12 pages of savings. Direct adds 268 over zero. The packed frame saves
125 pages over split here and 3,454 on the seven-scene box case. Its
advantage disappears at maximum text. The arena touches scratch as it
packs. The order matters. The seven-scene boxes follow a scene of text
so those packet pages remain resident.

Lazy starts the payload test with 24 blocks and reaches 26 at the
first measurement and 37 at seven scenes, exactly base’s initial 37.
It starts the grouped benchmark at 28 and reaches 30. It buys a smaller
initial commitment but moves potential failure from cell start to scene
attachment. Implicit zero alone retains the original fixed bounds.

### CPU timings

Three ordinary boots per benchmark binary. One pass forward (base,
zero, mask, typed, arena, split, direct, frame, cold, lazy, grow), then
reverse, then forward. Medians of boot means,
ranges in parentheses where shown. The machine was busy with other
work. Treat the comparisons as descriptive, especially individual
operations. The page-counting image was off.

Placement in µs, opening and walking the retained scenes into alternating
frames after priming both. 100 iterations for one scene, ten for seven.
This excludes rendering, readback and the inspector export.

| Layout | 32 | 4k boxes | 4k mixed | 4k text | 28k boxes | 28k mixed | 28k full text |
|---|---:|---:|---:|---:|---:|---:|---:|
| base | 2 | 295 (290–385) | 330 | 321 (317–403) | 4439 | 2826 | 2428 |
| zero | 2 | 272 (270–314) | 269 | 296 (291–315) | 3638 | 2191 | 2407 |
| mask | 2 | 311 (285–344) | 291 | 308 (286–316) | 3487 | 2530 | 2485 |
| cold | 2 | 301 (217–471) | 302 | 330 (273–369) | 3540 | 2322 | 2455 |
| typed | 2 | 344 (313–368) | 318 | 314 (294–320) | 3889 | 2482 | 2366 |
| split | 2 | 254 (230–280) | 264 | 332 (294–415) | 2326 | 2498 | 2812 |
| direct | 2 | 246 (228–380) | 277 | 322 (313–384) | 1789 | 2256 | 2463 |
| arena | 2 | 234 (224–254) | 296 | 308 (294–402) | 1769 | 2247 | 2411 |
| frame | 2 | 210 (208–235) | 272 | 310 (278–330) | 1541 | 1985 | 2704 |
| lazy | 2 | 316 (226–405) | 304 | 341 (278–357) | 3351 | 2268 | 2423 |
| grow | 2 | 247 (204–276) | 279 | 317 (260–360) | 1621 | 2351 | 2333 |

First five columns in ns per node. Puts include the already-made scene's
`make` call and constructing each record. Box and text columns use one
full scene. Reuse is the median of the 21 alternating-kind batch means.
Last three columns in µs from the unchanged grouped benchmark, five warmup
cycles then 100 cycles per boot. Apply covers 2,000 records (128,000 bytes).
Point and compose are per pointer change, four per cycle.

| Layout | Put box | Put text | Delete box | Delete text | Reuse | Apply | Point | Compose |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| base | 150 | 215 | 58 | 41 | 183 | 204 | 144 | 92 (91–106) |
| zero | 143 | 205 | 18 | 26 | 162 | 222 | 145 | 93 (89–95) |
| mask | 154 | 176 | 27 | 43 | 161 | 219 | 143 | 91 (91–94) |
| cold | 122 | 183 | 25 | 36 | 163 | 214 | 143 | 91 (76–137) |
| typed | 137 | 217 | 30 | 40 | 158 | 236 | 158 | 103 (93–118) |
| split | 126 | 262 | 37 | 31 | 176 | 203 | 133 | 85 (82–106) |
| direct | 121 | 221 | 29 | 30 | 177 | 203 | 131 | 85 (82–91) |
| arena | 154 | 287 | 30 | 41 | 190 | 218 | 145 | 90 (81–105) |
| frame | 137 | 213 | 34 | 26 | 161 | 215 | 140 | 87 (74–100) |
| lazy | 150 | 199 | 21 | 37 | 161 | 209 | 142 | 89 (72–94) |
| grow | 140 | 266 | 30 | 28 | 164 | 208 | 140 | 87 (72–89) |

### GPU and Home

[scenebench](../../tests/scenebench.c) with the matching standalone
compositor, 1280 × 800 memory Display at 60 Hz, including readback.
Each boot ran all scenes, 20 frames each. Medians of boot means with
ranges for repeated rectangle runs. Peak is the largest single rectangle
frame across boots. Put and delete are **client ring writes** in ns per
node, distinct from store calls above. Frame times are µs. Image is a
tile-sized image, text is 50 lines of 48 glyphs.

| Layout | Boots | Warm put | Delete | 1,000 rects | Peak | Present to shown | Image | Text |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| base | 3 | 40 | 14 | 2362 (2336–2522) | 3611 | 15895 | 2130 | 5791 |
| zero | 3 | 34 | 13 | 2454 (2247–2806) | 4000 | 15930 | 2257 | 5717 |
| mask | 1 | 36 | 13 | 2999 | 3584 | 15856 | 2514 | 6363 |
| cold | 1 | 40 | 13 | 2304 | 2671 | 15863 | 2120 | 5627 |
| typed | 1 | 103 | 37 | 2620 | 3083 | 15814 | 2329 | 6468 |
| split | 3 | 85 | 30 | 2601 (2383–2801) | 3640 | 15904 | 2377 | 5742 |
| direct | 1 | 32 | 12 | 2091 | 3199 | 15918 | 1972 | 5504 |
| arena | 1 | 45 | 15 | 2185 | 2430 | 15968 | 2152 | 5025 |
| frame | 3 | 35 | 13 | 2335 (2242–2739) | 3473 | 15870 | 2175 | 5728 |
| lazy | 1 | 120 | 37 | 2828 | 3544 | 15817 | 2741 | 6556 |
| grow | 1 | 38 | 13 | 2239 | 2657 | 15888 | 2178 | 5644 |

Every boot mean met the M4 4 ms budget. Ranges overlap and the host
load varied substantially. The client was identical even where its put
time tripled. There is no demonstrated end-to-end speedup here.

One ordinary offscreen Home boot per layout with a fresh store, first
three reported composites in µs including startup. One separate probe
boot per layout for resident 4 KiB pages and current 2 MiB blocks in
Home at the third composite. The blocks include growth after startup.

| Layout | Frame 1 | Frame 2 | Frame 3 | Pages | Blocks |
|---|---:|---:|---:|---:|---:|
| base | 41865 | 19169 | 4723 | 11646 | 57 |
| zero | 34701 | 19166 | 4613 | 5682 | 57 |
| mask | 43228 | 21330 | 5415 | 11198 | 57 |
| cold | 38816 | 20044 | 5673 | 5680 | 57 |
| typed | 45235 | 17565 | 3816 | 11254 | 57 |
| split | 47920 | 18789 | 6160 | 9418 | 57 |
| direct | 35984 | 18837 | 4531 | 5434 | 57 |
| arena | 33675 | 18805 | 4734 | 9410 | 58 |
| frame | 40822 | 21321 | 3510 | 9402 | 57 |
| lazy | 37518 | 19810 | 5545 | 5683 | 46 |
| grow | 37068 | 17806 | 3144 | 5438 | 49 |

All eleven had the same 166 inspector rows, including 50 glyph runs
(compare the tree without the header and timing trailer), and identical
PNG bytes, SHA-256
`a0d757a776cdba1c7b1af64692cd312f74d8767880e37a2c5650dcc43e6a1afe`.
Both native rects frames matched across all eleven (`5a85a46b89c18e5f`),
including all 30 expected refusals per boot.

### Semantics checked

- Every layout filled both snapshots, then deleted all nodes, reused
  the first slot and inspected both ends of the previous frame. It
  checked transparent black, clearing a held press, two different
  crops, paint changes, kind replacement and precedence.
- A separate [capacity test](../../tools/scene-payload/scene_capacity.g)
  marks all 57,344 packets across the two frames with distinct last
  words. It checks oversize and id refusals, empties the store after
  each frame, picks the last row and reads every marker back.
- The [state tests](../../src/tests/scene_states.g) cover interrupted
  motion, group ownership, invalid records and crop bounds after image
  replacement. I ran those on zero, mask, typed, split, direct, frame,
  arena and grow. Scripted quiet input passed on base, zero, direct
  and frame.
- On split and frame I also ran motion, bars (including the 28,720-row
  limit), pending picks, kit, Latin field, selection, list and pixel
  tests. These include selectable packets with source alone, malformed
  offsets, 1×, 1.5× and 2× glyph pixels and a canvas replaced before
  redraw. The arena list test keeps 4,082 full packets alongside four
  large lists and checks their final byte after eight packs.
- The synthetic capacity cases measure the store and its two frame
  destinations. They do not submit 28,672 draws to the GPU. The GPU
  comparisons use the existing workloads. No web, Pi or low-memory
  failure run.

## Reproduction

Use a clean checkout of this PR on the Mac. To pin the exact base after
merge, copy `tools/scene-payload` from this PR into a disposable checkout
of `8038a50fe`. The [preparation script](../../tools/scene-payload/prepare.sh)
creates fresh copies in `_build/study`. Use a fresh directory for a repeat.
The [extra make rules](../../tools/scene-payload/study.mk) use the
repository compiler, flags, objects and linker. A single layout can be
prepared and built on its own.

```sh
gmake -j8
./run.sh incognito=1 _build/tests/hello.bin
set -- base zero mask typed arena split direct frame cold lazy grow
sh tools/scene-payload/prepare.sh "$@"
for v in "$@"; do
  gmake -j6 -f Makefile -f tools/scene-payload/study.mk V=$v study
  gmake -f Makefile -f tools/scene-payload/study.mk V=$v layout
done
gmake -f Makefile -f tools/scene-payload/study.mk -o _build/initramfs.cpio _build/study/pages.cpio
```

Inspect `_build/study/$v/layout` for `T_2_Node` (retained), `T_Node` (wire),
`T_Style`, `T_Payload`, `T_Placed`, `T_Frame` and `T_Snapshot`. Search the
generated `tests.scene_ink.c` for `memset(&gv_nodes` and `memset(&gv_styles`.
Use the following commands per variant. Run timed boots serially, keeping
residency and pixel checks separate. The diagnostic command substitutes
only the study initramfs in the runner.

```sh
v=direct
d=_build/study/$v
for t in scene_payload scene_ink; do
  ./run.sh incognito=1 $d/tests.$t.bin
  sed 's|_build/initramfs.cpio|_build/study/pages.cpio|' run.sh |
    sh -s -- incognito=1 $d/tests.$t.bin
done
for t in scene_capacity scene_states scene_motion scene_bars scene_pick ui_selection ui_library latin_field; do
  ./run.sh incognito=1 $d/tests.$t.bin
done
for t in scene_pixels scene_list; do
  ./run.sh incognito=1 gpu=0 _build/apps/gpu.g.bin $d/tests.$t.bin
done
./run.sh incognito=1 compositor=0 gpu=2 $d/sys.compositor.bin _build/tests/scenebench.bin _build/apps/gpu.g.bin
./run.sh incognito=1 compositor=0 gpu=2 frames=2 $d/sys.compositor.bin _build/tests/rects.bin _build/apps/gpu.g.bin
./run.sh incognito=1 compositor=0 gpu=2 input=tests/quiet_pair.input $d/sys.compositor.bin _build/tests/quiet_pair.g.bin _build/apps/gpu.g.bin
set -- incognito=1 home=0 gateway=1 source=2 gpu=3 clipboard=4 fs=5 \
  $d/sys.home.bin _build/apps/gateway.g.bin _build/apps/source.bin \
  _build/apps/gpu.g.bin _build/apps/clipboard.g.bin _build/apps/fs.g.bin
_build/garden boot -n payload-study offscreen=1 "$@"
sleep 1
_build/garden tree -n payload-study > $d/home.tree
_build/garden shot -n payload-study -f $d/home.png
cp _build/payload-study.console $d/home.console
_build/garden halt -n payload-study
```

For Home residency reuse the positional arguments above in the probe
image. The three-second cutoff ends this otherwise persistent desktop
(status 3). Check for the third composite and the page count just before
it. Increase the cutoff if needed.

```sh
sed 's|_build/initramfs.cpio|_build/study/pages.cpio|' run.sh |
  sh -s -- timeout=3 agent=1 "$@"
```
