# 2026-12-18, A9 and G4, generated UI data in complete links

[Shared code](../shared-code.md#generated-data) ·
[Original layout experiment](linked-data.md) ·
[Generator inputs and records](../../tools/ui-assets/README.md)

Count the files a person needs to keep, including every named body.
Compare main at `89ae590341848569b034e1e5fab76d9f00a63dce` with the
production generators in this change. One collection per revision on
the [usual M5 Max](README.md#the-usual-machine), macOS 27.2, 16 KiB
host pages, Garden Linux 7.3.3 with 4 KiB pages under EL0, four vCPUs
and 2 GiB. The host was busy. These are byte counts, with no timing
or resident memory claim.

## Source and payloads

| Inputs | Before B | After B |
|---|---:|---:|
| Unicode declarations | 68,977 | 1,273 |
| Icons including the decoder | 47,534 | 3,346 |
| Unicode and CJK readers | 8,701 | 8,375 |
| All four G files | 125,212 | 12,994 |
| Six bodies outside G | 0 | 99,753 |
| G files plus bodies | 125,212 | 112,747 |

The two generators themselves shrink from 16,211 to 15,314 B.
Including the Makefile, the production text diff removes 268 lines and
adds 109. Tests, measurements and documentation are separate. The old
17 property chunks, printable digit converters, escaping and dispatcher
are gone. Five atlas helpers, 71 generated icon calls and the decimal
parser are gone. Art, indices, colors, scale and the 2,621,440-byte
expanded resource are unchanged. Nothing here defers acquiring it.

| Reachable constant | Stored B | Contents |
|---|---:|---|
| RANGES | 20,848 | 128 ASCII classes followed by 2,590 records of 8 bytes |
| CJK_SCRIPTS | 1,320 | 264 records of 5 bytes |
| DECOMPOSITIONS | 16,648 | 2,081 records of 8 bytes, including one byte of padding each |
| SPELLINGS | 13,800 | 3,450 scalars |
| COMPOSITIONS | 11,532 | 961 triples |
| RUNS | 35,605 | 290,816 alpha samples in 71 cells |

The [prototype](linked-data.md#generator-work) kept a printable ASCII
string and repeated ASCII in the ranges. Direct byte lookup in the first
blob removes both that encoding and 152 bytes of payload overall.

## Complete programs

The same mixed desktop as the original study uses Sketch, Home, UI
Gallery, UI Demo, Color Atlas, compositor, Gateway, GPU, Vault, QUIC,
filesystem, AP, clipboard and replicator. Count each Image once. Native
means independent N7 links in Garden. C means the stock G-to-C builds.
Count full files including headers, asset declarations, writable tails
and program interfaces. Count the union of reachable IDs in a single
catalog for each population. Include its 16-byte header, 40-byte rows,
inline bodies and two existing 64-byte font descriptors where present.
Fetching the optional fonts themselves is unchanged.

| Workload | C before B | C after B | Native before B | Native after B |
|---|---:|---:|---:|---:|
| Sketch | 437,524 | 325,508 | 554,592 | 441,344 |
| Home | 2,154,860 | 2,042,588 | 1,973,904 | 1,860,656 |
| UI Gallery | 744,540 | 632,748 | 800,512 | 687,264 |
| UI Demo | 457,820 | 345,932 | 596,512 | 483,264 |
| Color Atlas | 380,748 | 268,860 | 499,840 | 386,592 |
| Compositor | 899,780 | 875,500 | 888,848 | 863,920 |
| Desktop, 14 executables | 8,193,088 | 7,608,952 | 8,387,796 | 7,796,628 |
| Desktop with one selected catalog | 14,899,473 | 14,415,330 | 15,094,181 | 14,603,006 |
| World Text and GPU | 348,184 | 348,184 | 418,512 | 418,512 |
| Dedicated boot archive | 1,037,312 | 1,037,312 | 1,107,456 | 1,107,456 |

With one selected catalog, the desktop saves **484,143 B via C and
491,175 B via N7**. Checked desktop streams shrink from 12,861,264
to 11,666,976 B. All eight other desktop binaries and both dedicated
binaries remain byte-identical within each compiler. The dedicated
catalog holds only Inter and the outline shader, 86,459 B with rows.
The archive includes these, both programs, init, Bedrock and the cell
launcher. Both archives exclude the common Linux kernel and disk.

The general development initramfs, including many more programs and
tests, shrinks from 150,036,480 to 147,776,512 B. The general packaged
loader grows from 46,707,200 to 46,807,552 B including archive alignment.
A distribution shipping that loader alongside one retained desktop pays
this additional 100,352 B, leaving 383,791 B saved for the C build.
A dedicated system using that general loader would incur the growth too.

## Copies and allocation

The general development catalog grows from 19 to 25 entries and
6,873,779 to 6,973,772 B. That adds 99,753 B of bodies and 240 B of
rows. Its filled size grows from 1,679 to 1,703 pages. The 8 MiB
reservation stays fixed. Mapping the whole catalog takes 107 instead
of 105 units of 64 KiB per user. No mapping per new slot. The seven
asset users on this desktop already needed a catalog. The five kit
clients gain six slots each, the compositor gains only RANGES and AP
gains none. The 31 extra IDs are already charged in the binaries.
Each native link stores its IDs twice, once in the pool and again in
the manifest. The loader's fixed slot arrays do not grow.

The [stager](../../apps/init.c) packs each managed selection's own
union. It grows from 6,706,385 to 6,806,378 B. Two retained selections
with different catalog bytes cost two complete catalogs, even when
only one ID changes. Identical catalogs have one content hash. The
general loader's public copy is additional if also shipped. A bare
start can share the public catalog. Managed starts can bind the public
catalog and installed ranges through a slot table. Sixteen bytes per
extra place adds 496 B across the six users, within their existing
one-page tables. When the public copy cannot supply the selected IDs,
or for a trial boot, `boot_assets` can instead pack a private catalog
for each Image. Charge this path separately.

| Desktop backing saved | C filled KiB | Native filled KiB | C reserved KiB | Native reserved KiB |
|---|---:|---:|---:|---:|
| Executables alone | 568 | 584 | 2,432 | 640 |
| With one catalog | 472 | 488 | 2,432 | 640 |
| With one catalog and seven private copies | −28 | −12 | 2,112 | 320 |

**The fully private case can use more filled pages.** The seven
per-Image catalogs total 7,138,516 B before and 7,659,369 B after.
Five grow by 99,993 B each and the compositor by 20,888 B. AP stays
fixed. Together they add 125 filled pages and five 64 KiB reservations.
If a distinct public catalog is also resident alongside the retained
one, charge its 24 extra pages too. Home's C binary crosses below
2 MiB, explaining most of the larger reservation change. No executable
changes its initial RAM block count. Repeated starts sharing the same
Image earn no further savings.

Use [the backing model](linked-data.md#what-the-estimates-charge)
for the file and catalog rows. Round each separately to 4 KiB for
filled pages, and to 64 KiB below 2 MiB or whole 2 MiB blocks above
for reservations. The catalog stays live in the packed case. Exclude
common stacks, runtime, transient staging, GPU resources, compressed
transfer, storage metadata and cache replicas. Do not add alternate
deployment totals together.

## Reproduce

Use two fresh checkouts named `garden` and the
[Mac build dependencies](../running.md#build-dependencies), Python 3.11+
and HarfBuzz's `hb-shape`. Set `study` to the absolute path of the
[measurement script](https://github.com/playbit/garden/blob/3763ea731/tools/ui-assets/measure.py)
as it was at 3763ea731.
In each checkout, from its root, run

```sh
gmake -j8
python3 -Bu "$study"
```

The script reads the workload and [Unicode sweep](../../tools/executable-pages/data/tables.g)
from the checkout under test. It checks every native image against the
N7 LLD control and compares ordered slots with the C build. It creates
a dedicated archive from the two programs' own slots, boots it without
a source share and checks GPU readback. For each compiler, compare the
sweep and full-resolution atlas hashes, run the HarfBuzz comparison and
compare `_build/ui-data/{c,native}/icons.png` across revisions. See
[the offline test](../running.md) for the separate collection and
rollback exercise. Run `python3 tests/boot-assets.py` and
`python3 tests/text_line_break.py` after building the production tree.
