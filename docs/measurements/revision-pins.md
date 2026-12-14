# 2026-12-13, revision pins, mapping time and memory

Shared Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages,
Virtualization.framework, Garden Linux 7.3.3 with 4 KiB pages,
2,048 MiB, four vCPUs, EL0 cells without nesting. Each headless boot
used a fresh incognito 1 TiB device with 8 GiB initially formatted.
The two initramfs images used the same file list except for Bedrock
as `/init`. The baseline is `d575165b`. Each pair ran the baseline
first. All timed boots completed.

## Hello

Five alternating pairs with the same [Hello](../../tests/hello.c).
One million synchronous NOPs and one million batched, 1,000 per doorbell.

| Image | Synchronous ns | Median ns | Batched ns | Median ns |
|---|---|---:|---|---:|
| Step 5 | 3743, 1733, 1472, 1526, 1518 | 1526 | 8, 7, 8, 7, 8 | 8 |
| Revision pins | 4319, 1695, 1432, 2000, 1813 | 1813 | 9, 7, 7, 8, 31 | 8 |

The synchronous median was higher with pins. Both ranges were wide
on the shared host. The first pair was the slowest in both builds.

## Snapshot mapping

Three alternating pairs with [revision](../../tests/revision.c) and
[revreader](../../tests/revreader.c). The reader times the mapping call.
It reads one byte per block **after** the timer stops. The writer still
has a live mapping for the first call. The second reader shares the
first reader's revision after the writer closes. For the last call
both earlier snapshot handles have closed.

| Image | Blocks | Writer open, µs | Shared, µs | Reopened, µs |
|---|---:|---|---|---|
| Step 5 | 1 | 43, 37, 57 | 4, 4, 10 | 98, 72, 84 |
| Revision pins | 1 | 30, 32, 25 | 2, 3, 2 | 19, 19, 23 |
| Step 5 | 32 | 1698, 1597, 1720 | 95, 42, 55 | 1546, 1570, 2178 |
| Revision pins | 32 | 1011, 4647, 864 | 7, 6, 8 | 938, 949, 1063 |

A new pin verifies the committed bytes at map time. With no resident
snapshot frame, the first access reads and verifies the saved leaf again.
A map timing alone excludes this second read and the grant fault.

## Notification delay

The writer samples the host clock just before calling commit. The
reader samples it on handling `REVISION`, before refreshing its view.
Each boot reports the average of nine intervals in microseconds.

| Image | Boot averages, µs | Median, µs |
|---|---|---:|
| Step 5 | 700, 653, 669 | 669 |
| Revision pins | 2070, 3160, 2513 | 2513 |

This interval increased in all three pairs. It includes scheduling and
the reader's clock call. For example, on round five of the first pair
Bedrock reported 324 and 431 µs for the two store commits, while the
reader observed 485 and 6,977 µs from commit call to notification.
The timings do not isolate the cause of the additional delay.

## Metadata

AArch64 Clang record layouts for [the pool](../../bedrock/space.c)
and [the core](../../lib/ostore.h), in bytes.

| Record | Baseline | Revision pins |
|---|---:|---:|
| Window | 24 | 32 |
| Pool unit | 48 | 48 |
| Per-Space state | 136 | 144 |
| Pin including worst-case masks | — | 12,488 |

The window table grows by 16 KiB per cell. Pool tables for 1,024 units
stay at 60 KiB. Each snapshot pin uses a 104-byte prefix followed by
up to 516 masks of 24 bytes each. A zero leaf touches no masks and a
whole extent touches eight. Only touched pages need backing. The arena
reserves up to 1/32 of startup room and reuses slots at their high water
mark. One list head per bitmap page adds 512 bytes at 8 GiB and 64 KiB
at 1 TiB before page rounding.
