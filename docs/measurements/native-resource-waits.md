# 2027-01-01, native waits at their resources, work and time of an exchange

Native G's scheduler searched every waiting task for a match. A wait is now
in the list of [what it waits for](../concurrency.md#waiting-inside-a-cell).
The scheduler still looks through every Channel up to the highest it has had
for what to ask Bedrock, and through every task for the next deadline.

*Before* is `134cb6b39`, which has [tables that grow](native-record-tables.md).
*Older* is `92a3d4600`, without those. *Waits* is this change.

## What the scheduler reads for one round trip

[`tests.waits`](../../src/tests/waits.g) passes an int to another task and
back, beside tasks and Channels that have nothing to do with it. Each
64-byte line that the scheduler reads or writes counts once for each send,
receive and select. Within a cell the counts repeat exactly. Between cells
they vary by a few lines with how the two cells meet. One boot of each.

| Beside | Older | Before | Waits |
|---|---:|---:|---:|
| **Two tasks in one cell** | | | |
| nothing | 67 | 68 | 69 |
| 80 idle Channels | 227 | 228 | 227 |
| 80 parked receives | 1,314 | 1,389 | 717 |
| 80 parked sends | 1,193 | 1,197 | 557 |
| 80 selects with a deadline | 1,516 | 1,520 | 795 |
| 80 sleeping tasks | 1,192 | 1,196 | 551 |
| nothing, after 80 Channels closed | 227 | 228 | 229 |
| itself a select of 16 | 253 | 251 | 262 |
| **Two cells** | | | |
| nothing | 168 | 44 | 44 |
| 80 idle Channels | 326 | 244 | 199 |
| 80 parked receives | 1,005 | 1,064 | 665 |
| 80 parked sends | 871 | 868 | 511 |
| 80 selects with a deadline | 1,102 | 1,105 | 758 |
| 80 sleeping tasks | 944 | 919 | 514 |
| nothing, after 80 Channels closed | 321 | 284 | 197 |

## Time

Mac mini with an Apple M4 Pro, 14 logical CPUs, macOS 27.0.1 and 16 KiB Mac
pages, at a load of about 5. Otherwise the [usual Garden
VM](README.md#november-2026-mac-setups), 4 KiB Linux pages, EL0 without
nesting, one VM at a time with a disposable store. 20 rounds in turn.
Medians, with full ranges for `ping_pong`.

| ns | Older | Before | Waits |
|---|---:|---:|---:|
| `tests.ping_pong`, two tasks in one cell | 60.4 (51–70) | 55.0 (53–70) | 85.4 (62–88) |
| `tests.ping`, two cells | 2,862 | 2,775 | 2,816 |

Each build has two modes in `ping_pong`, which a boot keeps. The faster ones
are 51.5, 54 and 63, and the slower ones of *waits* are near 85. An exchange
with nothing beside it costs 9 ns or more than before, for putting each wait
in a list and taking it out. `tests.ping` shows no difference beyond its
spread.

`tests/hello` is C and holds none of this code. It ran on the image as the
control.

## Memory

| Bytes | Older | Before | Waits |
|---|---:|---:|---:|
| Zero-filled data of the scheduler (`coro.o`) | 429,229 | 235,301 | 240,709 |
| Code of the scheduler | 52,745 | 55,850 | 55,233 |
| A task record | | 1,536 | 2,032 |
| A Channel record | | 160 | 192 |

A task has room for the 32 cases of a select, and a case grew from 32 to
48 bytes for its place in a list. That is 512 bytes of the growth. Queue links for the
old searches went.

## Repeat

```sh
git show 134cb6b39:lang/native/coro.c > _build/before.c
python3 -B tests/waits.py --rounds 5 before=_build/before.c waits=lang/native/coro.c
```
