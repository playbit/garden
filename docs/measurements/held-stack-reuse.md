# 2026-12-27, buffers of records with slices keep their pages, ns and ms

**A project with 500 saves opens in 286 ms, where it took 4,147 ms.**
Making a small buffer whose elements keep slices takes 16 ns, where it took
15.9 µs. The native compiler's service had the same cost and opens the
project in 1.86 s, from 6.26 s.

## The cause

A buffer of records with slices puts the records at the start of its
[data stack](../stacks.md) and what their slices hold 1 GiB further up. Since
[stacks belong to live values](live-data-stacks.md), a new value keeps 16
pages of the last one's, counted from the start of the stack. Everything in
the second half was past them. So each such buffer unmapped the last one's
slices with a call to Bedrock and faulted them in again with another, however
small both were. A stack freed with pages up there was also put on offer at
once.

Replaying a save projects all 32 files of the project again, and makes
several such values for each. A service with counters in its runtime printed
them each time its unmaps doubled. This is the last line of an open, so the
whole open made more:

| | Calls | Time in them |
|---|---:|---:|
| Values with slices that took a stack in need of work | 592,659 | |
| `STACK_UNMAP` | 128,000 | 0.49–0.83 s |
| of a stack with pages in its second half | 126,488 | |
| `STACK_MAP` | 132,039 | 1.14–1.37 s |

The times are the range over three opens. Delivering the faults comes on top.
With the change, a service with counters had made 1,986 unmaps and 3,800 maps
at its last line.

`live_bench` had no buffer of records with slices, so the change that brought
the cost did not show it.

## The change

The runtime tracks where the pages of each half end. A value with slices
keeps the first 16 pages that a dead one left in either half, and unmaps
only what is past them. A buffer that
grows in the first half while its slices have pages in the second now gets a
range of pages at a fault, where it got one.

## Opening the project

`tests/record-lookup.py`'s project of 500 saves on 32 files, in ms. Each boot
opens it once. Medians and ranges of nine boots, or three for native G.

| Service built by | Before | After |
|---|---:|---:|
| the C path | 4,147 (4,103–4,442) | 286 (280–292) |
| native G | 6,264 (6,260–6,348) | 1,858 (1,848–1,869) |

The commit before stacks belonged to live values, with the same record
lookups, took 282–292 ms from the C path. Its native service did not link, so
whether the native 1.86 s is as before is not known. Little of it is the cost
above: a native service with counters had made 2,494 unmaps when it had
49,120 maps, 0.17 s in all, about half way through. The C service maps less
than a tenth as often.

## Single values

`tests.live_bench`, one turn of a loop. Each boot prints the least of its 15
rounds. These are medians of four alternating pairs of boots for the C path
and three for native G:

| Turn | C before | C after | Native before | Native after |
|---|---:|---:|---:|---:|
| Buffer of one record with slices | 15.9 µs | 16.2 ns | 32.7 µs | 24.2 ns |
| Buffer of 4,096 records with slices | 170 µs | 93 µs | 329 µs | 135 µs |
| Buffer local to a function | 2.3 ns | 2.1 ns | 6.2 ns | 6.4 ns |
| 64 KiB buffer, then a small one | 3.20 µs | 3.22 µs | 8.67 µs | 8.68 µs |

The ranges for one record are 15.7–16.3 µs → 16.1–16.5 ns from the C path
and 25.3–33.9 µs → 24.2–24.3 ns from native G. For 4,096 they are 170–171 →
93–93 µs and 273–353 → 129–176 µs.

`tests/hello`, medians of six alternating pairs: 1,080.5 (1,078–1,084) →
1,081.5 (1,080–1,087) ns synchronous and 5 → 5 ns batched.

## What it costs

- The pages that dead values leave on stacks that small values reuse come to
  at most 8 MiB in a cell, from 4 MiB. All 64 stacks need a buffer with
  slices for that.
- A buffer with more than 64 KiB in a half still gives the excess back at
  each reuse. 512 records with a name and 20 numbers took 2.7 µs before
  stacks belonged to live values, and about 25 µs now, in a probe that is not
  in the repository.
- The memory share left to a cell was within 2 MiB of main's at every step of
  another such probe, with buffers of up to 30,000 records.

## Setup and limits

Mac mini, M4 Pro, macOS 27.0.1, 16 KiB host pages. Headless VMs with
2,048 MiB and 4 CPUs, Linux 7.3.3, 4 KiB guest pages, no nesting. *Before* is `cell/` of `1317d12b4` under this
change's other sources. Both used one kernel, init and client. The native
`live_bench` ran on a second Mac mini of the same model. Other work ran on
both, so the pairs alternate. The same C pair on the second one, under more
load, opened the project in 10.5 s and 338 ms.

## Run it again

```sh
python3 -B tests/record-lookup.py
./run.sh incognito=1 _build/tests/live_bench.g.bin
python3 -B tests/compiler/build.py tests.live_bench.main
./run.sh incognito=1 _build/native/programs/tests.live_bench.main.bin
```
