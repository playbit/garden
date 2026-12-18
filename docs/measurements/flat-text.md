# 2026-12-18, native flat links, executable text groups

[Milestone 14, A9](../lang_plan.md#share-physical-pages-where-it-pays) ·
[G4](../system.md#retaining-a-selection) · [Plan](../shared-code.md#plan-after-n7)

**Six private branches are enough.** Across six independently linked
desktop programs, ordinary direct calls left no common immutable
pages. Placing 24 bytes of branches at the end of an existing private
page produced 12 matching pages. Padding the group to a page boundary
produced 13. Each flat file ran separately in Garden. The executable
remains complete, including every called body.

For the mixed desktop, **Packed** adds 1.75 KiB to transfer for a
potential 240 KiB reduction in page backing. **Padded** adds 8.5 KiB
for 260 KiB. Padded also kept private code in place across a small
reader edit. On a dedicated installation neither saves anything.
These are opportunities for Image backing. The current loader still
retains every complete file.

## What changed in the link

Use the [N7 test compiler](../../tests/compiler/linker.py) on main
`70b766f900328cf647412004bda7e9c11e72cbfe`. For every program, the G
linker in Garden produces the ordinary flat control. Its companion
pre-fixup object linked by LLD must produce identical bytes. The
experiment changes **only that test object** and uses the same LLD
path for the alternative links, with the same SDK, support objects,
section collection, unmerged constants and disabled relaxation.
This measures a host prototype, including the cost of its ELF round trip.
There are no changes to the shipping compiler or launcher.

Reuse the [independent selection](independent-code-groups.md) from
each job's checked instances. Keep `cell_main` first. Fit whole private
functions into the gap before the next 4 KiB boundary in input order.
Fill any remaining gap with zeros. Keep the original literal pool intact,
including assets and namespace data. Retain every function exactly once.
No layout adds unreachable functions. World Text reaches only the smaller
Font group. The eight desktop services have neither group and keep their
stock files.

| Link | Rule |
|---|---|
| Stock | Ordinary N7. |
| Closed | Remove members calling outside the set until no more leave. Only `gvar.between`, `outline.low` and `outline.high` survive, 632 bytes in all. |
| Direct | Put members with no calls out first, then the rest, sorting each part by checked identity. Keep direct calls to the SDK and private G bodies. |
| Packed | Use the original independent order. Put the six branches immediately **before** the group. Copy its diagnostic names immediately after its code. Resume private code at the next instruction boundary. |
| Padded | Same as Packed, resume private code at the next page boundary. |

```mermaid
flowchart LR
  P["Private functions"] -->|"BL"| G["Aligned Text code"]
  G -->|"BL at fixed displacement"| S["Last 24 B of preceding private page"]
  S -->|"B"| R["Private readpoints"]
  S -->|"B"| A["Five SDK routines"]
  R -->|"Three calls to truetype.be"| G
```

A branch stub is one AArch64 `B`. It preserves the link register from
the caller's `BL`. Each Image places the six slots at offsets −24
through −4 in steps of four. The last slot targets `readpoints`, whose
stack slot depends on the program. The others target `app_failure`,
`app_range`, `app_unpack`, `memmove` and `memset`. The test checks
that the same page contains private function code.

[Relocation](../../tools/executable-pages/groups/relocate.py) moves the
body symbols and all relocation sites, adjusts section addends and
redirects external calls in the two stub layouts. The linker resolves
both branch legs. Independently decode the linked instructions against
the original references and the link map. Check direct calls and calls back into
the group, taken addresses, ADRP/ADD register pairs, diagnostic contents,
other literals and private globals. For globals use the control address
plus the measured BSS displacement. Compare every unrelocated part of
each body and the original pool byte for byte. Check the entry, fault
branch, runtime, flags, RAM blocks, immutable boundary, ordered asset
list and program trailer. The digest B covers all final bytes.

## Complete files and backing

The two layouts without stubs yield **zero** matching immutable pages
across the desktop, even searching every page offset. Direct has 459
call sites to targets outside Text. In the stub layouts each of these
calls lands on a local branch. Sketch has 114 incoming calls, Home
168. Those counts include three calls from `readpoints` back into
the group. The verifier also checks one taken address in Sketch and
ten in Home.

Text has 51,840 instruction bytes in 48 functions. Packed makes the
first 49,152 bytes eligible. It leaves 2,688 instruction bytes and
250 copied name bytes on the next page with private code. Padded fills
the remaining 1,158 bytes with zeros. Its 53,248 bytes match exactly
in all six clients. The group starts at byte 73,728 in Sketch and
81,920 in Home. In both cases the stubs fit in existing private
backing. No separate page, allocation, import table or additional
identification bytes in the executable.

The [mixed desktop](independent-code-groups.md#count-whole-images-once)
has six clients and eight unchanged services. Count complete files
for transfer without compression and each distinct file once for
retention. These are static byte counts. Today's cache reuses a
complete binary across starts. No new cross-binary sharing occurs
on the running system.

| Desktop link | Complete files B | Branch B | Copied names B | Added padding inside G code B | Other link alignment change B | Sum of tails B |
|---|---:|---:|---:|---:|---:|---:|
| Stock | 8,335,620 | 0 | 0 | 0 | 0 | 37,124 |
| Closed or Direct | 8,335,716 | 0 | 0 | 84 | +12 | 37,220 |
| Packed | 8,337,412 | 144 | 1,500 | 128 | +20 | 34,820 |
| Padded | 8,344,324 | 144 | 1,500 | 7,064 | −4 | 37,636 |

Tail is file length minus the header's immutable boundary rounded down
to 4 KiB. It is copied on each start. Alignment can move the boundary
to another page. The table counts one start each. Count the private
copy separately from retained file backing. For example, two starts
of Sketch retain one 544 KiB page-rounded file in every layout, with
two copies of 1,536 B stock, 1,824 B Packed or 2,976 B Padded.

### Opportunity with one range

Sum the complete file sizes rounded up individually to guest pages.
Charge a matching group once by exact bytes. Keep unmatched Images
whole. The page-rounded sum **before** reuse stays the same in all
five links for these installations. The savings below subtract all
file growth after rounding. They exclude any future mapping and
index structures. They do not predict resident frames.

| Population | Stock backing KiB | Extra transfer B, Packed / Padded | Potential saving KiB, Packed / Padded |
|---|---:|---:|---:|
| Sketch and Home | 2,424 | 576 / 2,880 | 48 / 52 |
| Idle desktop | 5,764 | 592 / 2,896 | 48 / 52 |
| Working with Sketch | 6,308 | 880 / 4,336 | 96 / 104 |
| Mixed desktop | 8,168 | 1,792 / 8,704 | 240 / 260 |
| World Text and GPU | 412 | 176 / 1,888 | 0 / 0 |

Idle is Home and the compositor with Gateway, GPU, Vault, QUIC, FS,
AP, Clipboard and Replicator. Mixed adds UI Gallery, Color Atlas and
UI Demo to Working. The dedicated display owner uses all 28 Font
members. Its stock installation transfers 418,512 bytes. The extra
bytes buy no reuse. No C services, store or build caches, mapped
blobs, BSS, stacks or separate runtime page enter the totals.

[Garden's allocator](../../bedrock/cap.c#L90-L100) rounds a Memory
object to 64 KiB and objects of at least 2 MiB to whole 2 MiB blocks.
The mixed desktop reserves 8,704 KiB in every complete-file layout.
For either stub layout model one 64 KiB allocation for the common
range and apply the same rounding to each remaining piece.

| Reservation change relative to stock | Sketch and Home | Idle | Working | Mixed | Dedicated |
|---|---:|---:|---:|---:|---:|
| Both private pieces in one object | −64 KiB | −64 KiB | −128 KiB | −320 KiB | 0 |
| Separate private prefix and suffix objects | +64 KiB | 0 | 0 | −128 KiB | 0 |

These are hypothetical backing reservations. The two pieces would
still need their own virtual positions. A contiguous prefix, a shared
middle and a private suffix can turn one RX interval into three,
even when both private parts fit in one object. A live test would
have to measure the extra regions, page tables, accounting and
reclamation in both views. No existing cell charge changes here.

## Revisions

A new call at the start of Sketch changes its file but preserves the
whole selected range. Rejecting `n <= 0` in `std.text.truetype.be`
grows Text by 28 bytes. Sketch and Home agree on the new group. No
complete old group matches the new one.

| Simultaneously retained | Matching range savings KiB, Packed / Padded |
|---|---:|
| Sketch with its unrelated edit | 48 / 52 |
| Sketch before and after the reader change | 0 / 0 |
| All three Sketch revisions | 48 / 52 |
| Sketch and Home on both reader revisions | 96 / 104 |

**Padding also keeps later addresses stable in this edit.** Padded
absorbs the 28 bytes without moving the suffix. Outside the group,
112 of Sketch's 135 immutable pages match at the same offsets across
the reader change, with a longest run of 47. Home has 440 of 469,
longest run 104. Packed has zero and one respectively. Stock has
zero and two. These incidental matches are excluded from the table.
A different edit can exhaust the padding.

## Execution checks

Run each of the six clients, three edits and World Text under each
of five links in a fresh Garden. Use ordinary support programs. A
Sketch run has a stock Home, and a Home run needs no Sketch. Check
Home on screen, the Sketch canvas, client first frames, compositor
GPU round trip and World Text's depth and occlusion checks. The
initial GUI attempt exceeded the macOS socket path limit before boot.
All 50 cases ran from a shorter copy of the same build.

Add one caller to the existing `tests.text` workload. Its Text pages
must equal the corresponding desktop revision. At runtime
`truetype.be "" 0 0` must print 0 before the edit and −1 afterwards.
Both versions run the existing shaping and outline checks and traverse
the composite é glyph 60,000 times, yielding 2,160,000 curves. This
exercises the call to the private reader and its calls back into Text.
The verifier checks diagnostic addresses and bytes statically. These
runs do not deliberately trigger a trap.

Time each batch of 10,000 paths with the guest counter. Discard one
warmup batch and use the median of five. Rotate the five layouts
through five orders then reverse each order. Compare each boot with
Stock from its own round. Each pass contains 50 timed boots and five
additional changed-reader boots for correctness. The first pass
varied substantially during the run, so repeat it in full.

| Layout | Pass 1 µs/path, median (min–max) | Paired change | Pass 2 µs/path, median (min–max) | Paired change |
|---|---:|---:|---:|---:|
| Stock | 7.41 (6.01–15.22) | — | 5.31 (5.13–6.66) | — |
| Closed | 6.94 (5.73–16.18) | −5.0% | 5.51 (5.00–6.86) | +2.8% |
| Direct | 8.38 (5.66–18.34) | −6.3% | 5.46 (4.97–7.08) | +1.4% |
| Packed | 9.46 (5.93–20.93) | −1.4% | 5.48 (5.14–7.24) | +4.1% |
| Padded | 8.41 (6.35–16.15) | +4.3% | 5.63 (5.28–6.73) | +4.4% |

Paired change is the median of the ten within-round percentage changes.
Padded was about 4% slower in both passes. Packed changed direction.
Even the second pass's paired changes ranged from −1.2% to +24.2%
for Packed and −0.8% to +29.4% for Padded. Treat the result as a
possible hot-path cost. The layouts change code locality as well as
adding a branch on each executed outgoing call. This test cannot
isolate the branch cost. First frames were functional checks only.

## Identification and build cost

One warmup, five measured rounds per program. Alternate exporter
order and rotate link order. Each entry is median / minimum / maximum
wall time in **ms**, except the last row. Input and output byte checks
run each round.

| Stage | Sketch | Home | World Text |
|---|---:|---:|---:|
| Ordinary export | 71.08 / 70.31 / 72.65 | 125.39 / 118.98 / 130.28 | 66.35 / 65.18 / 73.64 |
| Extra cost of identity export, paired | 1.25 / 0.79 / 3.87 | 7.46 / 2.01 / 15.36 | -1.36 / -5.00 / 7.17 |
| Ordinary guest encode and link | 90.48 / 88.77 / 92.80 | 439.74 / 430.37 / 449.38 | 39.24 / 38.51 / 46.91 |
| Read test files and join IDs | 3.69 / 3.51 / 3.98 | 20.82 / 18.66 / 22.34 | 2.27 / 1.99 / 2.38 |
| Closed placement and rewrite | 3.05 / 2.48 / 3.17 | 14.57 / 12.62 / 14.85 | 1.68 / 1.29 / 1.68 |
| Direct placement and rewrite | 2.63 / 2.55 / 2.77 | 13.21 / 11.84 / 13.80 | 1.39 / 1.26 / 1.47 |
| Packed placement and rewrite | 3.25 / 3.13 / 4.03 | 14.00 / 13.28 / 14.22 | 1.66 / 1.65 / 1.72 |
| Padded placement and rewrite | 3.44 / 3.00 / 3.46 | 14.42 / 13.31 / 14.88 | 1.71 / 1.60 / 1.84 |
| Host link, Stock object | 129.31 / 128.37 / 134.55 | 136.46 / 128.39 / 141.24 | 123.89 / 121.21 / 146.77 |
| Host link, Packed object | 130.23 / 128.35 / 133.93 | 143.55 / 131.22 / 152.56 | 121.31 / 116.36 / 134.26 |
| Host link, Padded object | 133.75 / 127.23 / 140.12 | 136.32 / 129.20 / 147.02 | 125.86 / 121.17 / 144.58 |
| Packed verification | 5.67 / 5.42 / 5.98 | 31.16 / 30.72 / 33.24 | 2.61 / 2.58 / 2.97 |
| Packed match, µs | 17.12 / 16.96 / 17.29 | 17.20 / 17.10 / 18.78 | 9.81 / 9.73 / 9.92 |

The private exporter recomputes the checked graph and prints 27,039,
158,527 and 16,979 bytes respectively. The negative paired median
for World Text falls inside the timing variation. No record survives
in the binary. With candidate offsets already known, the last row
times 1,000 warm SHA-256, copy and exact byte comparisons per round,
in µs per hit. It excludes cold I/O, a search for ranges and any
future index. This prototype passes offsets through test code only.

The guest row measures an ordinary checked-stream request through the
VM socket, including encoding, linking and returning the file. The
host link rows include temporary object writes, make, LLD, objcopy
and nm. They start with an encoded object. The experiment uses the
ordinary link map to place the group and check its results. Do not
interpret the host timings as the incremental cost of changing N7.
For example the extra Python placement and rewrite alone took 3.25 ms
for Sketch and 14.00 ms for Home with Packed. An integrated linker
would already have the sections and references in memory.

## Decision

Keep the ordinary link for a single client. For the desktop, compare
Packed with Padded again after the independent size and data studies.
A split into three objects can cost more than the original pair.
Before any production change, require evidence that the private pieces
can share an allocation, that actual resident savings justify the
extra mappings and that the hot-path cost is acceptable. A live test
can use the same complete binaries. The loader needs no provider or
program-start changes.

## Reproduce

Mac17,7 M5 Max, macOS 27.2, 16 KiB host pages, Homebrew Clang and
LLD 23.1.5, Python 3.14.7. Garden Linux 7.3.3, four vCPUs, 2 GiB,
4 KiB guest pages, EL0 without nesting. Use an Apple silicon Mac
with the [Garden dependencies](../running.md#build-dependencies)
and Python 3.10 or later on PATH.
From a checkout with this probe, put the pinned sources and probe
under a short path for the Mac runner's Unix sockets. Run the
scripts serially. They share the compiler suite's temporary controls.

```sh
set -eu
root=$(mktemp -d /private/tmp/flat.XXXXXX)/garden
mkdir "$root"
git archive 70b766f900328cf647412004bda7e9c11e72cbfe | tar -x -C "$root"
study=tools/executable-pages/groups
cp "$study"/*.py "$root/$study/"
cd "$root"
gmake -j8
python3 -Bu "$study/sample.py"
python3 -Bu "$study/flat.py"
python3 -Bu "$study/execute.py"
PYTHONPATH="$study" python3 -Bu -c 'import execute; execute.outlines()'
python3 -Bu "$study/timing.py"
```

[Collection](../../tools/executable-pages/groups/sample.py) compares
the checked stream to the stock exporter and joins the test-only
identity records to the body symbols. [Linking](../../tools/executable-pages/groups/flat.py)
writes the ordinary and experimental binaries under `_build/groups`
and prints lengths, digests, reference counts and population costs.
[Execution](../../tools/executable-pages/groups/execute.py) uses
disposable instances. [Timing](../../tools/executable-pages/groups/timing.py)
rechecks each link against the saved binary.
