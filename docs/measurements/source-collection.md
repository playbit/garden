# 2026-12-16, Source collection, time and scratch space

A recipient with 16 Sketch revisions can keep all 16 while tracing
the shared source once. The earlier collector verified 16 programs
and expanded 22,784 objects. The new collector verifies object hashes
on 2,129 lookups, expands 1,484 objects and checks no programs.
An edge into a shared subtree still costs a lookup.

## Collecting a full set of pins

Compared with c0bfe238 on the [usual M5 Max](README.md#the-usual-machine)
running macOS 27.2 with 16 KiB host pages. Host Clang at -O1 with trapping
UBSan. Each sample starts a fresh process, inserts cached objects and
installed pins in a disposable local map, compacts it and times one
`share_collect` with nothing to discard. Seven pairs, alternating which
build goes first. Wall time in milliseconds, median (minimum–maximum).
Only the collector is timed. Both versions count lookups, expansions and
program checks.

| Pinned roots | Before | Shared traversal | Peak graph workspace touched before → after, KiB |
|---|---:|---:|---:|
| Sketch, 1 | 37.426 (34.607–40.010) | 1.106 (0.911–1.789) | 17,184 → 368 |
| Sketch, 16 | 526.339 (496.032–694.697) | 0.966 (0.951–1.269) | 17,184 → 384 |
| Independent, 1 | 1.179 (0.983–1.329) | 0.049 (0.044–0.247) | 11,424 → 176 |
| Independent, 16 | 6.457 (4.887–7.342) | 0.496 (0.407–0.534) | 11,424 → 224 |

The Sketch fixtures use `sketch.named` and edits to the title in
`sketch.client.screen`. Each revision adds four objects to the first
1,424. The independent programs each have a private chain of 40 helpers.
Both collectors expand all 1,312 objects at 16 independent pins. Fixture
generation used the compiler and a checked transfer walk for each root.

Dropping the first pin before timing the sweep exercises the writer.
In five more alternating pairs, reclaiming four exclusive Sketch objects
took 0.959 ms (0.947–1.132), down from 480.709 ms (469.980–491.360).
Reclaiming 82 independent objects took 0.433 ms (0.420–0.443), down from
4.954 ms (4.653–5.113).

## Guest round trips

Two pairs of boots in opposite order, same Mac, Linux 7.3.3, 4 KiB guest
pages, four vCPUs, 4 GiB, EL0 without nesting. Each boot used a fresh
copy of the same offline profile with 16 locally authored Sketch pins.
After listing the pins, send seven collection requests on one agent
connection. Each sweep found nothing to delete.

| Boot order | Before, ms | Shared traversal, ms |
|---|---:|---:|
| Before first | 378.971 (372.771–388.680) | 1.391 (1.260–2.038) |
| Shared traversal first | 347.703 (343.865–354.990) | 1.049 (1.021–1.646) |

The separate startup refresh of filesystem asset holds still walks each
pin and is outside these times. Earlier probes under concurrent builds
and with a different image's build grants are excluded from this series.

## Space bound

The host table reports the maximum increase in resident pages of the graph
workspace sampled with `mincore` around each call. It excludes stack
and the mapped KV store. The old writer also advanced the KV allocation
frontier by 28 pages of 4 KiB for 16 Sketch pins. Its temporary mark keys
were removed before commit. The new empty sweep writes nothing.

The bitmap reuses 67,125,248 of the 78,332,872 bytes reserved for build
passes. The existing 1,310,728-byte walk area is separate. No workspace
or store allocation was added. One bit per possible byte offset covers
the entire 512 MiB KV mapping. One bit per 4 KiB page tracks which
512-byte slices have been cleared this collection.

A single Sketch in a maximum-sized mapping touched 368 KiB of graph
workspace. To exercise the upper bound, a separate probe marked and
tested the last byte of every one of the 131,072 pages. That touched
65,568 KiB including host page rounding. The first pass took 8.883 ms
and the next eight took 2.739–3.005 ms. This isolates bitmap work.
A full store scan and deletion costs depend on the actual records.
