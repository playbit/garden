# 2026-12-18, A9, immutable data in independently linked G programs

[Milestone 14](../lang_plan.md#share-physical-pages-where-it-pays) ·
[Shared code, step 2](../shared-code.md#plan-after-n7) ·
[Payload simulation](literal-suffix.md)

**Use existing blob constants for generated data on the desktop.**
Keep ordinary literals where they are. On the mixed desktop, 589,920 B
come out of the executables. Even sending the six new assets once,
the catalog plus executable files shrink **489,775 B**. The filled-page
estimate saves **488 KiB** with today's mechanism. An extra mapping for
the longest common suffix would save about **315 KiB**. These alternatives
overlap. I would skip the live split-mapping experiment for this data.

Ship only the blobs needed by the selection on a dedicated device.
World Text needs none of the six. Putting them unconditionally in its
system image adds 100,145 B on disk and 24 filled pages to the catalog
without shrinking either executable. Keep flat links there too.

## What moved

Each job sees one checked program, one runtime and the pinned support
objects. No joint link or profile. Use main's N7 test compiler in Garden.
Ordering keeps all functions in their original order. An Image still has its own
complete executable, identity and declared assets.

- **Flat** uses the existing placement. G literals follow G instructions,
  ahead of more SDK code and read-only data.
- **Ordered** records STRING occurrences of at least 512 bytes during
  lowering. The cutoff includes medium icon runs and skips most UI labels.
  After stack planning, keep the other pool bytes in order. Leave length
  modulo four zero bytes at each removal to preserve aligned records.
  Sort distinct payloads by increasing length and unsigned bytes and
  redirect symbolic references before relocation. Right-align this tail
  at the next 4 KiB end after read-only data plus payloads. No extra
  section in the binary. The word at 56 still ends the immutable prefix.
  Data, assets and program interface follow. Price even subpage misses.
- **Blob** uses the flat compiler on a separate source tree. Replace
  generated strings and readers together. Keep the 128-byte ASCII fast
  path. The existing checker chooses sorted slots and the normal linker
  emits them in both the pool and trailer. Use a public system catalog
  for the experiment.

```mermaid
flowchart LR
  S[Sketch] -->|checked strings| L[Independent N7 link]
  H[Home] -->|checked strings| M[Independent N7 link]
  L -->|final 4 KiB pages| C[Compare ranges and suffixes]
  M -->|final 4 KiB pages| C
  U[Unicode tables] -->|blob ID| B[Asset catalog]
  B -->|same table bytes| S
  B -->|same table bytes| H
```

## Final bytes

The same four checked streams as the [earlier simulation](literal-suffix.md)
now have **86,599 equal bytes at the immutable end** in complete N7
binaries. That is 21 whole pages and 583 bytes. The remainder crosses
a page with other data. Sketch, Gallery, UI Demo and Color Atlas agree
for all 24 candidate pages. Home has an extra 715-byte string inside
the sort. The compositor only uses the smaller property table.

| Program | Flat B | Ordered B | Blob B | Sorted B | End pad B | Internal pad B |
|---|---:|---:|---:|---:|---:|---:|
| Sketch | 554,496 | 557,312 | 441,472 | 100,111 | 2,737 | 71 |
| Home | 1,922,096 | 1,925,664 | 1,809,072 | 100,826 | 3,494 | 74 |
| UI Gallery | 800,432 | 803,136 | 687,392 | 100,111 | 2,641 | 71 |
| UI Demo | 596,416 | 598,272 | 483,392 | 100,111 | 1,777 | 71 |
| Color Atlas | 499,744 | 499,968 | 386,720 | 100,111 | 145 | 71 |
| Compositor | 888,848 | 889,344 | 864,064 | 23,625 | 487 | 1 |
| AP | 616,496 | 618,688 | 616,496 | 512 | 2,192 | 0 |
| World Text | 271,952 | 274,656 | 271,952 | 2,192 | 2,704 | 0 |
| GPU | 146,560 | 146,560 | 146,560 | 0 | 0 | 0 |

End pad precedes the sorted bytes. Other alignment changes too. The
mixed desktop adds 13,473 B of end padding, 359 B inside the pool and
24 B net elsewhere. On Sketch the shared word becomes 557,056 and
the last 86,016 B there match the bytes ending at 1,925,120 in Home. SHA-256 of this suffix
is `40e01696111a309df7de91dbeebcf1f7022ddd453ff70c40815528212473f3c7`.

## Which workloads benefit?

The desktop is the [independent text study](independent-code-groups.md)
population. Take the first seven programs above plus Gateway, GPU,
Vault, QUIC, filesystem, clipboard and replicator. The four-client row
uses the first four alone. Count one start per Image. File totals below
exclude catalog bytes. Page counts show redundant immutable pages
anywhere in flat, ordered and blob links, in that order.

| Population | Flat B | Ordered B | Blob B | Duplicate pages |
|---|---:|---:|---:|---:|
| Four clients | 3,873,440 | 3,884,384 | 3,421,328 | 0 / 70 / 0 |
| Mixed desktop | 8,335,620 | 8,349,476 | 7,745,700 | 0 / 95 / 0 |
| Sketch, compositor, GPU | 1,589,904 | 1,593,216 | 1,452,096 | 0 / 0 / 0 |
| World Text and GPU | 418,512 | 421,216 | 418,512 | 0 / 0 / 0 |

Desktop bytes copied from the private file tail per set of starts are
37,124 / 22,308 / 41,124. The initial RAM block counts stay fixed on
the desktop. Seven programs already map assets. Their slots grow from
38 to 69, with 30 new slots in five clients and one in the compositor.

**Savings vs flat in bytes**, filled pages / rounded reservations.
Positive saves space. Count all six new blobs once even on a miss.
Whole and suffix include layout costs. Reusing one binary for a
second start produces no additional win.

| Population | Whole | Suffix | Blob |
|---|---:|---:|---:|
| Four clients | 179,840 / 196,224 | 241,152 / 261,632 | 356,352 / 524,288 |
| Mixed desktop | 273,920 / 261,632 | 322,944 / 327,040 | 499,712 / 655,360 |
| Sketch and Home | −8,192 / 0 | 77,568 / −256 | 131,072 / 262,144 |
| Sketch, compositor, GPU | −4,096 / 0 | −4,096 / 0 | 45,056 / 131,072 |
| World Text and GPU | −4,096 / 0 | −4,096 / 0 | −98,304 / 0 |

For example, ordering costs five extra desktop pages before sharing.
The complete range removes three copies of 24 pages with four participants.
The suffix removes four copies of 21 with five participants. The latter
buys 49,024 more bytes at page granularity. Both need a loader change.
On the small UI installation, blobs save only 37,663 B of transfer
including the catalog. A second retained payload copy would outweigh
that gain.

## Simultaneous Sketch revisions

Pair the original with each independent build. The two unrelated edits
add a startup print. The icon edit replaces the placeholder with solid
ink. Include both blob versions for the latter. These are additional
savings compared with holding the corresponding two ordinary binaries.

| Edit | Flat / ordered / blob file B of revision | Whole / suffix pages | Whole / suffix / blob filled B saved |
|---|---:|---:|---:|
| Short message | 554,560 / 557,312 / 441,536 | 24 / 24 | 89,856 / 89,856 / 131,072 |
| 17,001-byte message | 571,536 / 573,696 / 458,512 | 0 / 0 | −8,192 / −8,192 / 131,072 |
| First icon | 553,936 / 557,312 / 441,472 | 0 / 23 | −8,192 / 85,760 / 94,208 |

At reservation granularity each matching pair loses the 256 B allowance.
Each blob pair saves 262,144 B on this catalog boundary. The unrelated
large literal displaces every page while all the generated IDs survive.
The icon edit changes one ID. The blob pair even has 106 identical
immutable pages elsewhere in its two binaries. No credit for these or
the five incidental matches in the flat icon pair.

## Generator work

The [transcoder](../../tools/executable-pages/data/assets.py) takes the
checked-in outputs as inputs, so the run needs neither a Unicode download
nor a Swift graphics toolchain for regeneration. These are actual replacement G readers
and bytes. No generator has been changed on main.

| Blob | Encoding | Bytes |
|---|---|---:|
| Properties | Little-endian u32 scalar and flags | 21,000 |
| Japanese face scripts | u32 scalar, one byte | 1,320 |
| Decompositions | u32 scalar, u16 index, byte count, zero | 16,648 |
| Spellings | u32 scalars | 13,800 |
| Compositions | Three u32 scalars | 11,532 |
| Icons | Alpha in the high nibble, run length minus one in the low | 35,605 |

[Unicode generation](../../tools/ui-assets/text-properties.py) already
has the sorted numeric records. Write them directly. Drop printable
base-64 digits for these tables, escaping, 160-record chunks and the
generated range dispatcher. One binary search covers all 2,625 property
records. The CJK reader loses its variable-width digit decoder. Keep
normalization exclusions, recursive expansion and the original sort.
The [icon generator](../../tools/ui-assets/gen.swift) can emit a byte
for each run of at most 16 pixels. Keep ink checks, names, coordinates
and the enum. Drop decimal formatting and parsing, five generated
helpers and 71 calls. Still expand to a zeroed 2,621,440-byte black
and white RGBA resource and hash it. Shipping that expanded atlas would
cost 2.5 MiB before catalog overhead.

The two generated files shrink from 116,511 to 4,714 B. With their
two text readers, 125,212 to 12,864 B. Add 99,905 B of raw data
and six 40-byte catalog entries separately. Count a changed ID and
its bytes together when publishing or retaining an old selection.
The prototype measures source and checked input, not generation time.

## What the estimates charge

Count each distinct complete executable once. For each strategy, sum
the whole objects rounded up to 4 KiB for filled pages and separately
to 64 KiB for [reservations](../../bedrock/cap.c), then to whole 2 MiB
blocks at and above 2 MiB. Both include all code and the private file
tail. Count the catalog delta once. Exclude common runtime, writable
RAM, stacks, transient compiler storage, GPU resources, kernel metadata
and store replicas. These are backing estimates, not measurements of
resident frames or changes to cell charges.

For ordering, the candidate is all whole pages entirely inside the
sorted payload, excluding the partial first page. Compare either that
**entire range** or, among Images with the same last page, walk
backwards until the first disagreement in the cohort. This **suffix**
chooses one common range for the cohort, no overlapping subgroups.
Use exact byte equality for each decision. Charge each match once in
its own allocation and each Image for everything remaining packed into
one private allocation, plus an illustrative 128 B per participant
as in [the text study](independent-code-groups.md). The unlimited
duplicate-page count compares all final immutable pages anywhere,
one vote per Image per value. It is an upper bound for these links.

The aligned end leaves no immutable metadata after the candidate.
A hit would still split one RX mapping in two, taking the initial
[region list](../../bedrock/cell.c) from three to four and requiring
one more read-only mapping in Bedrock per start. [vm_make](../../bedrock/task.c)
allows three and only the first can be read-only. The addresses and
page count of the compared range stay fixed. A retained full copy of
each binary would cancel the proposed saving. There are no stubs or
extra mappings in the runs here.

The [system catalog](../../bedrock/host.c) grows from 6,873,779 to
6,973,924 B, or from 1,679 to 1,703 filled pages. Its reservation
stays 8 MiB. Each [mapping](../../bedrock/mailbox.h) grows from 105
to 107 units of 64 KiB. [Init](../../apps/init.c) can give a read-only
clone for public assets. [cell_blobs](../../cell/assets.c) maps the
whole catalog even when only one slot is used. The second map of the
same handle reuses its window. No extra mapping per slot. The native
support's pointer and length arrays are fixed capacity. Include one
extra 32 B ID per new slot at each of the two locations in the
binary, already counted in the file sizes. Keeping both icon versions
costs a further 35,492 B in the catalog, for 1,712 filled pages total.
This counts the running catalog. A retained initramfs copy also carries
the payload. Separate installed selections may need their own catalog
copies and private or paged assets have different costs.

## Preparation and source processing

The desktop's checked inputs total 12,742,736 B flat or ordered and
11,549,840 B with blobs. Each full kit client exports 228,576 fewer
bytes and the compositor 50,016 fewer. This reduction did **not**
consistently shorten preparation.

Host milliseconds per program, median (min–max) of six rotations after
collection, 22-case run. Export includes process startup, reading the
tree, checking and writing the stream. Build times the test port round
trip with that stream and support objects already in memory, including
transport, fresh child, native generation, placement, relocation and
returning all bytes. Ordering uses its own VM and prints a padding
counter. The comparison excludes the separate ELF and LLD checks, asset
generation, persistence, verification on a cache hit and VM startup.

| Program | Layout | Export ms | Build ms |
|---|---|---:|---:|
| Sketch | Flat | 90.7 (82.0–97.2) | 112.6 (105.5–113.5) |
| | Ordered | 87.3 (80.2–101.2) | 113.3 (111.9–118.0) |
| | Blob | 95.0 (90.3–112.2) | 108.1 (100.4–120.1) |
| Home | Flat | 139.5 (130.4–148.8) | 454.5 (439.8–479.1) |
| | Ordered | 128.6 (124.7–141.2) | 454.2 (444.5–502.6) |
| | Blob | 136.2 (126.9–154.0) | 477.4 (447.9–499.5) |

Other builds and VMs ran on the host. An earlier six rotations before
adding the Unicode sweep had build medians of 153.6 / 153.4 / 144.6 ms
for Sketch and 812.5 / 901.5 / 898.7 ms for Home, overall ranges
138.2–209.3 and 724.9–1,054.7 ms. The 63 original links repeated
byte for byte.

Scanning the mixed desktop after linking took 105.0 µs (104.5–105.8)
for whole ranges and 55.3 µs (51.2–62.9) for suffixes. Seven batches
of 1,000 in host Python, median and range of per-batch means. Copy
each candidate afresh, group by exact bytes or final page with Python
dictionaries, then compare earlier pages for suffixes. This prices
one implementation of discovery in memory. It excludes verification
of the full executable and any mapping work.

A separate C cell uses Sketch's exact manifest and times its first
`cell_blobs` with the architectural counter. Six alternating boot pairs
gave **10.15 µs** (8.17–12.08) with three slots and **11.85 µs**
(9.13–14.08) with nine. Six more pairs with the revised capture recipe
gave 10.25 (9.13–13.13) and 11.37 (9.54–23.63) µs respectively.
The system catalog is already open. This includes
mapping a fresh window and finding the slots, excluding init's hash
check, touching all payloads and decoding. The private archive with
six entries added grew from 149,367,296 to 149,467,136 B, including
archive padding. Only the catalog changed in that archive. The
measured native binaries run from the share.

Dumping UI Demo's whole benchmark sometimes stalled before the final
scene, twice with blobs and once with flat placement. Successful captures
of frame 22 matched across all three. The cause is unresolved. Run that
benchmark without frame dumps and compare the static icon and text grid
instead. No Pi sample.

## Reproduce

Mac17,7 M5 Max, macOS 27.2, 16 KiB host pages, Python 3.14.7,
Garden Linux 7.3.3, 4 KiB guest pages, EL0 under Virtualization.framework
without nesting, four vCPUs and 2 GiB per VM. Use a fresh checkout
named garden with the [Mac dependencies](../running.md#build-dependencies).
Run from its root. The scripts use Python 3.11 or newer and the
[existing N7 harness](../../tests/compiler/linker.py). To pin the inputs
with this PR checked out, keep the measurement scripts in that checkout.

```sh
set -eu
study="$PWD/tools/executable-pages/data"
scratch=$(mktemp -d)
mkdir "$scratch/garden"
git archive 70b766f900328cf647412004bda7e9c11e72cbfe | tar -x -C "$scratch/garden"
cd "$scratch/garden"
gmake -j8
./run.sh incognito=1 _build/tests/hello.bin
python3 -Bu "$study/collect.py"
python3 -B "$study/report.py"
python3 -Bu "$study/run.py"
```

[Collect](../../tools/executable-pages/data/collect.py) applies the
[placement experiment](../../tools/executable-pages/data/order.patch)
only under `_build/immutable`. The fixed 512-span test limit fits this
corpus. The order VM uses a private share. The stock VM emits both
controls and their pre-fixup objects. Require exact agreement with LLD
(no relaxation or merging) and the stock header, runtime, namespace,
asset and program checks. [Check](../../tools/executable-pages/data/check.py)
reconstructs the ordered pool independently from the checked stream and
stock ELF, requiring the exact occurrence counts and disjoint spans.
Compare every private byte including the computed task stack size,
diagnostics and namespace records. Decode every G literal ADRP/ADD,
including both register fields, and require its expected final address.
Check the immutable end, leading zero fill, private tail and slot order.
The `spaces` fixture reads a persistent count in the named namespace
`shared` and looks up its Unicode properties. Check the header pointer
and all 84 declaration bytes with and without a preceding asset manifest.
Also supply the declaration separately to the ordered Unicode sweep link.
Check its address and contents and confirm the last page stays intact.

[Report](../../tools/executable-pages/data/report.py) compares bytes and
prices each population. [Run](../../tools/executable-pages/data/run.py)
uses private images, incognito disks and headless GPU readback.
[The sweep](../../tools/executable-pages/data/tables.g) hashes the
properties, script, decomposition and recomposition results for every
code point. Compare its output, 42 shaping cases and the captured UI
frames, including the two different versions of the icon atlas.

SHA-256 of concatenated binaries in collector order, 23 per row.

| Layout | Digest |
|---|---|
| Flat | `a04c37b8ffeffabe0cd2b9813bd73d0a967d7cbc943c9acfbf6ca9f662b2209b` |
| Ordered | `e390157798474006db7e9217401f34543efeccc0647d22208e19ba0d67e2552d` |
| Blob | `c00a10ce4876cd6010e23256ad1b88c1d74015c6056b71c7f212d133defcce05` |
