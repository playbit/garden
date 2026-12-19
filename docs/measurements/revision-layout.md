# 2026-12-18, native flat links across revisions

[Milestone 14, A9](../lang_plan.md#share-physical-pages-where-it-pays) ·
[G4](../system.md#retaining-a-selection) · [Decision](../shared-code.md#reuse-between-revisions)

**Keep ordinary placement.** Padding worked on two real Home fixes.
It saved no pages across any of the 12 feature updates that changed
the executable. Across those updates it added 227,168 bytes raw and
15,528 after compression. Retaining the distinct merged binaries cost
255,792 more bytes. Keep whole-file identity and flat mappings. Only
reconsider padding for a workload dominated by small successive edits
that can actually use the unchanged pages.

## Placement

The [Text experiment](flat-text.md#revisions) absorbed a 28-byte edit
in one aligned group. Can the same idea work throughout a program
without selecting a special group?

**Blocks** takes the N7 bodies in emission order, 16 at a time. Round
each block, including the last partial one, up to 512 bytes with zeros.
Count from the first G instruction. Skip a gap if it would take total
padding over 3% of the original G instructions. This aims for about
16 bytes per function on average and gives a single growing function
access to the whole gap. No sorting, stubs or literal padding.

```mermaid
flowchart LR
  A["16 bodies · 8,400 B"] -->|304 B gap| C["Next block at 8,704"]
  B["Same block grows 28 B"] -->|276 B gap| C
  D["Instead grows 400 B"] -->|416 B gap| E["Next block at 9,216"]
  C --> F["Fix references and compare final pages"]
  E --> F
```

The example assumes enough budget. If the count of bodies changes,
the boundaries can change throughout the file. Even with no movement
after a block, callers can change when a target moves inside it. A
new literal can shift the addresses of later literals independently.

[Build](../../tools/executable-pages/groups/revisions.py) each case
in a new source tree. The checked exporter and N7 choose live bodies
and specializations before placement. Require the instrumented export
to agree with the ordinary stream and the ordinary native link to
equal the LLD control. Only the test object goes through placement.
Reuse the [relocation checks](../../tools/executable-pages/groups/relocate.py)
against the original body bytes and references. Decode direct calls,
taken addresses, global and literal references, keeping diagnostic
bytes in the original pool. Check entry, fault branch, RAM, immutable
boundary, runtime digest, flags, ordered assets and program trailer.
B hashes the complete result. Compare all bytes after a second export,
encode and link in reverse order in a fresh compiler VM.

## Inputs

Replay merged edits on the compiler, SDK and standard library at
`89ae5903`. Replace the entire Sketch namespace at each Sketch commit.
For Home replace Home, desktop and Sketch together, including their
root files. This keeps the corresponding desktop record types and
drawing views together. The historical trees used different compiler
intrinsics and shaders. These are app revisions on a fixed platform.
The merge series samples feature updates. The two shorter series
follow individual edits within those features.

For each app separately, also branch from the pinned sources. Guard
a machine selection or a palette press, add a character to the title,
reject nonpositive widths in the shared TrueType reader, add a startup
call to a new function, remove it by returning to the base, grow a
diagnostic or page-full message by 8,192 repetitive bytes and stress
the reader with 32 negative-width checks. The last two are synthetic
size tests. The long string compresses unusually well.

## Accounting

[Compare](../../tools/executable-pages/groups/compare_revisions.py)
complete 4 KiB pages below both immutable boundaries, at equal file
offsets only. Record every maximal contiguous match as a half-open
page interval. Count an unchanged B once in storage and skip its
update. For retention across history, charge each distinct executable
once, then model storing each identical (offset, page bytes) once.
Keep all tails. For updates, omit only pages present in the immediate
predecessor and concatenate the remaining bytes in file order.
Compress each full file and each remainder separately with zlib level
6. The remainder is an opportunity before metadata and verification
costs. No delta is sent. External asset bodies, runtime pages and
source are outside the executable byte counts.

## Merged revisions

**No identical pages between distinct builds**, even against all
earlier revisions of the same program. Thus both layouts had zero
runs, and omitting matching pages saved zero transfer bytes. Three
Sketch updates kept the entire executable identical in both layouts.
The checked input stayed the same even when other entry points
changed. Exclude those three from the page totals.

| History | Distinct files | Retained bytes | Updates | Immutable pages in updates | Update bytes | Compressed bytes |
|---|---:|---:|---:|---:|---:|---:|
| Home ordinary | 9 | 17,029,440 | 8 | 3,705 | 15,194,992 | 5,896,421 |
| Home Blocks | 9 | 17,259,712 | 8 | 3,756 | 15,401,440 | 5,910,259 |
| Sketch ordinary | 5 | 2,724,496 | 4 | 536 | 2,203,184 | 924,837 |
| Sketch Blocks | 5 | 2,750,016 | 4 | 540 | 2,223,904 | 926,527 |

Home runs from #410 through the six drawing phases with cursor
and model work interleaved (#420, #422, #423, #429, #430, #440,
#444, #456). Each transition changes the body count, from 1,576
to 1,700 overall. Padding ranges from 22,540 to 27,560 bytes.
Sketch runs through #325, #357, #368, #371, #374, #369, #423 and
#440, from private sheets to side-by-side drawings. Padding ranges
from 4,144 to 5,564 bytes. Even keeping 289 bodies from #368 to
#371 did not help. Their instructions grew by 1,004 bytes.

## Inside two pull requests

Measure these histories separately. Their endpoints can overlap the
merged builds. Each pair of counts below is ordinary / Blocks.

| App and revision | Change | Matching pages | Runs | Longest run |
|---|---|---:|---:|---:|
| Home #456 from `e41da2ee` to `69945870` | Paste capacity | 0 / 1 | 0 / 1 | 0 / 1 |
| → `4e19b34d` | Page long definitions | 3 / 4 | 3 / 4 | 1 / 1 |
| → `a7dc0257` | Advance past raw bytes | 4 / 474 | 4 / 6 | 1 / 328 |
| → `9d92d552` | Reuse the decoder | 4 / 474 | 4 / 6 | 1 / 328 |
| Sketch #423 from `864b30a3` to `5a9ba87c` | Show the page-full notice at any width | 0 / 0 | 0 / 0 | 0 / 0 |

Home's `revision.definition` grew 576 bytes into a gap of 212, moving
the next block by 512. The next two edits grew it by 48 bytes and
shrunk it by 24 in a block with 148 bytes initially spare. Both
kept 474 of 488 pages. For Sketch, `client.sheet` grew 80 bytes with
only 60 to spare. The first block grew by 512 and some UI functions
also changed order. The other two steps of #423, from `7275a712`
to `864b30a3` and from `5a9ba87c` to `cbf9ddfe`, kept Sketch identical.

**Storage.** The five Home files cost 9,867,840 / 10,001,648 bytes.
Crediting all equal-offset repeats once per extra copy leaves
9,822,784 / 5,991,664 bytes, including matches to nonadjacent builds.

**Updates.** Four complete transfers cost 7,895,040 / 8,001,296 bytes
or 3,065,737 / 3,071,941 compressed. Omitting matching pages would
leave 7,849,984 / 4,097,808 bytes or 3,052,176 / 1,581,461 compressed.
Almost all of the opportunity came from the last two edits. The one
changed Sketch file cost 554,592 / 558,736 bytes or 233,157 / 233,530
compressed with or without page matching.

## Controlled edits

Each cell gives **matching pages / run count / longest run in pages**.
Ordinary Home starts at 481 pages and Blocks at 488, Sketch at 135
and 136. File and page counts include the effect of link alignment.
The script prints the denominator and ranges for every edit.

| Edit | Home ordinary | Home Blocks | Sketch ordinary | Sketch Blocks |
|---|---:|---:|---:|---:|
| Local guard | 1 / 1 / 1 | 462 / 20 / 91 | 0 / 0 / 0 | 129 / 3 / 87 |
| Title +1 byte | 406 / 4 / 342 | 412 / 4 / 348 | 37 / 5 / 19 | 37 / 5 / 19 |
| Reader +28 bytes | 2 / 2 / 1 | 478 / 7 / 163 | 0 / 0 / 0 | 118 / 5 / 65 |
| Add startup function | 1 / 1 / 1 | 1 / 1 / 1 | 0 / 0 / 0 | 0 / 0 / 0 |
| Remove it | 1 / 1 / 1 | 1 / 1 / 1 | 0 / 0 / 0 | 0 / 0 / 0 |
| Literal +8 KiB | 14 / 6 / 9 | 15 / 6 / 10 | 2 / 2 / 1 | 3 / 3 / 1 |
| Reader +2 KiB | 2 / 2 / 1 | 2 / 2 / 1 | 0 / 0 / 0 | 2 / 2 / 1 |

Home's reader grew from 480 to 508 bytes. Its block had 104 spare
bytes and kept the next block at 646,656 relative to `cell_main`.
Sketch had 204 spare bytes and kept the next block at 240,640.
The larger reader moved both by 2,048 bytes. The two local edits
grew by 36 and 24 bytes in gaps of 328 and 68 respectively.
Adding the startup function grew the instructions by just 76 bytes
but shifted block membership and added a literal.

| Reader +28 B | Pad B | Full B | Compressed B | Remaining B | Compressed remainder B |
|---|---:|---:|---:|---:|---:|
| Home ordinary | 0 | 1,973,936 | 766,527 | 1,965,744 | 764,130 |
| Home Blocks | 26,504 | 2,000,448 | 768,053 | 42,560 | 16,470 |
| Sketch ordinary | 0 | 554,624 | 233,121 | 554,624 | 233,121 |
| Sketch Blocks | 4,116 | 558,736 | 233,534 | 75,408 | 28,813 |

**Resident memory.** Today's loader still retains complete files.
For two versions of the reader, model the single longest run in one
object with the rest of each file in one private object each. Apply
[64 KiB rounding and the 2 MiB threshold](../../bedrock/cap.c#L90-L100).
Blocks changes Home's hypothetical reservation from 3,968 to 3,392
KiB and Sketch's from 1,152 to 960 KiB. On the overflowing Sketch
edit a one-page match would instead cost another 64 KiB. There is
no range to share in the changed merged builds. Reservation is
separate from touched frames. Extra mappings, private tails per
start, page tables and reclamation would also matter. This study
provides no evidence of a net resident saving.

## Build and execution time

[Time the pinned apps](../../tools/executable-pages/groups/run_revisions.py)
once for warmup and six times for measurement, alternating the two
host links. Median / minimum / maximum wall ms. Other builds on the
machine contributed load during this study.

| Stage | Home | Sketch |
|---|---:|---:|
| Ordinary checked export | 147.16 / 128.84 / 185.60 | 91.40 / 77.87 / 108.43 |
| Ordinary N7 encode and link | 496.25 / 473.02 / 630.27 | 107.55 / 94.38 / 131.90 |
| Host link ordinary object | 167.45 / 141.76 / 197.00 | 154.14 / 143.85 / 194.17 |
| Blocks placement | 1.41 / 1.10 / 1.73 | 0.29 / 0.27 / 0.43 |
| Blocks ELF rewrite | 10.60 / 9.60 / 12.11 | 2.05 / 1.84 / 2.49 |
| Host link Blocks object | 152.00 / 144.09 / 200.00 | 153.50 / 141.92 / 192.80 |
| Blocks verification | 35.04 / 31.56 / 39.95 | 5.97 / 5.63 / 7.12 |

The guest row includes VM socket traffic. Both host links start
with encoded objects and include object writes, make, LLD, objcopy
and nm. Placement and rewrite start with parsed inputs. The timing
excludes study setup, extraction of the test object and comparison
between revisions. These stages cannot predict integrated linker cost.

Time composite é outline traversal inside Garden with the guest
counter. Each boot discards one batch and takes the median of five
more, 10,000 paths each. Alternate order in ten paired boots per
layout. Ordinary took 5.136 µs/path (4.987–5.307), Blocks 5.219
(5.088–5.610). Median paired change +2.29% (−1.87% to +7.06%).
This is a possible locality cost. The benchmark uses the shared reader
in a separate text program with its own layout.

In six alternating pairs in disposable offline instances, Home boot
through observing its on-screen message took 462.9 ms (455.7–480.6)
ordinary and 456.4 (452.7–500.2) with Blocks. Starting an already
pushed Sketch through first frame in a stock Home took 56.2 ms
(38.8–71.9) and 53.7 (43.5–58.9). These include CLI overhead and,
for Home, VM startup and polling. No clear startup effect.


## Reproduce

Mac17,7 M5 Max, macOS 27.2, 16 KiB host pages, Homebrew Clang and LLD
23.1.5, Python 3.14.7, zlib 1.2.12. Garden Linux 7.3.3, 4 KiB pages,
four vCPUs, 2 GiB, EL0 without nesting. Use the [Mac dependencies](../running.md#build-dependencies),
Python 3.10+ and a checkout with the listed history. Use a short path
for Mac sockets. Run serially because the N7 controls share filenames.

```sh
set -eu
repo=$PWD
git fetch origin refs/pull/423/head refs/pull/456/head
root=$(mktemp -d /private/tmp/rev.XXXXXX)/garden
mkdir "$root"
git archive 89ae590341848569b034e1e5fab76d9f00a63dce | tar -x -C "$root"
study=tools/executable-pages/groups
cp "$study"/*.py "$root/$study/"
cd "$root"
gmake -j8
python3 -Bu "$study/revisions.py" "$repo"
python3 -Bu "$study/compare_revisions.py"
python3 -Bu "$study/run_revisions.py"
```
