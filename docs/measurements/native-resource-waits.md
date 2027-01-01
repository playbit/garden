# 2027-01-01, native waits at their resources, work and time of an exchange

Native G's scheduler searched every waiting task for a match, every Channel
up to the highest it has had for what to ask Bedrock, and every task for the
next deadline. A wait is now in the list of [what it waits
for](../concurrency.md#waiting-inside-a-cell), a Channel in a list while
its receive credit has to change, and the deadlines in a heap.

*Before* is `134cb6b39`, which has [tables that grow](native-record-tables.md).
*Older* is `92a3d4600`, without those. *Waits* has the lists for waits only,
*now* all three changes.

## What the scheduler reads for one round trip

[`tests.waits`](../../src/tests/waits.g) passes an int to another task and
back, beside tasks and Channels that have nothing to do with it. Each
64-byte line that the scheduler reads or writes counts once for each send,
receive and select. Within a cell the counts repeat exactly. Between cells
they vary by a few lines with how the two cells meet. One boot of each.

| Beside | Older | Before | Waits | Now |
|---|---:|---:|---:|---:|
| **Two tasks in one cell** | | | | |
| nothing | 67 | 68 | 69 | 65 |
| 80 idle Channels | 227 | 228 | 227 | 63 |
| 80 parked receives | 1,314 | 1,389 | 717 | 63 |
| 80 parked sends | 1,193 | 1,197 | 557 | 65 |
| 80 selects with a deadline | 1,516 | 1,520 | 795 | 65 |
| 80 sleeping tasks | 1,192 | 1,196 | 551 | 65 |
| nothing, after 80 Channels closed | 227 | 228 | 229 | 65 |
| itself a select of 16 | 253 | 251 | 262 | 101 |
| **Two cells** | | | | |
| nothing | 168 | 44 | 44 | 42 |
| 80 idle Channels | 326 | 244 | 199 | 42 |
| 80 parked receives | 1,005 | 1,064 | 665 | 43 |
| 80 parked sends | 871 | 868 | 511 | 42 |
| 80 selects with a deadline | 1,102 | 1,105 | 758 | 44 |
| 80 sleeping tasks | 944 | 919 | 514 | 43 |
| nothing, after 80 Channels closed | 321 | 284 | 197 | 43 |

## Time

Mac mini with an Apple M4 Pro, 14 logical CPUs, macOS 27.0.1 and 16 KiB Mac
pages, at a load of about 5. Otherwise the [usual Garden
VM](README.md#november-2026-mac-setups), 4 KiB Linux pages, EL0 without
nesting, one VM at a time with a disposable store. 20 rounds in turn.
Medians, with full ranges for `ping_pong`.

| ns | Older | Before | Waits | Now |
|---|---:|---:|---:|---:|
| `tests.ping_pong`, two tasks in one cell | 60.4 (51–70) | 55.0 (53–70) | 85.4 (62–88) | 61.8 (60–63) |
| `tests.ping`, two cells | 2,862 | 2,775 | 2,816 | 2,785 |

All but *now* have two modes in `ping_pong`, which a boot keeps. The faster
ones are 51.5, 54, 63 and 61.5. So an exchange with nothing beside it costs
about 8 ns more than before, for putting each wait in a list and taking it
out. On an M5 Max the same exchange, built for the Mac, took 1,290 instructions
before and 1,410 now. `tests.ping` shows no difference beyond its spread.

The M5 Max that took the counts had a load of 70 to 100, so its times say
only how large the difference is. Two rounds in turn, medians in ns within
one cell:

| Beside | Older | Before | Now |
|---|---:|---:|---:|
| 80 parked receives | 7,251 | 6,186 | 74 |
| 80 parked sends | 7,780 | 3,875 | 85 |
| 80 sleeping tasks | 2,785 | 1,864 | 200 |

While a task sleeps the scheduler reads the clock every 64 turns, which is an
exit from the cell each time.

`tests/hello` is C and holds none of this code. It ran on the image as the
control.

## Memory

| Bytes | Older | Before | Now |
|---|---:|---:|---:|
| Zero-filled data of the scheduler (`coro.o`) | 429,229 | 235,749 | 241,197 |
| Code of the scheduler | 52,745 | 55,858 | 54,101 |
| A task record | | 1,536 | 2,072 |
| A Channel record | | 160 | 224 |

A task has room for the 32 cases of a select, and a case grew from 32 to
48 bytes for its place in a list. That is 512 bytes of the growth. Queue links for the
old searches went.

## Repeat

At the commit of this entry, as the scheduler before it holds 128 tasks and
152 Channels and the workload now waits with up to 1,000.

```sh
git show 134cb6b39:lang/native/coro.c > _build/before.c
python3 -B tests/waits.py --rounds 5 before=_build/before.c now=lang/native/coro.c
```
