# 2026-11-20, data stack growth, supervisor trips and record appends

On an Apple M5 Max, the five supervisor calls in a warm 1 MiB stack
growth took 158 µs. They accounted for 81% of the measured EL0–KVM gap.
A Garden buffer appending 5,000 records took 721 µs on its first fill,
489 µs after a trim and 42 µs when it reused its mappings.

## Why four trips appeared in the earlier count

In [Stack range grants](stack-range-grants.md), the timed app and the app
that counted supervisor events had different RAM layouts. The latter's
System inspection buffer moved the beginning of the backing-page pool
from `0x4008a000` to `0x40118000`. A supervisor trace of the original
binaries found these successful grants, all for stack 1:

| Binary | Stack page where each grant starts | Pages granted on each call |
|---|---|---|
| Timed `tests/stack` | 1, 3, 4, 117, 256 | 2, 1, 113, 139, 4 |
| Earlier counter app | 1, 3, 4, 256 | 2, 1, 252, 4 |

The test retains page 0, then writes pages 1 through 256 inclusive.
Trimming the previous 16 MiB returns both data and directory pages to
the same free list. Each grant needs contiguous backing in one RAM unit.
In the timed app the first recycled runs break after 2, 1 and 113 pages.
In the counter app the third run supplies all 252 pages up to the aligned
1 MiB boundary. In both apps page 256 starts the next grant. Both get 259
aliases for 256 writes. All requests fit the quota and existing RAM.

## Separating the costs

Twelve rounds rotated the order of unmodified EL0, traced EL0 with the
same pool start, the four-call counter layout and unmodified KVM. The
trace timed each synchronous `STACK_MAP` call from inside the cell. After
the normal loop, it revoked all 259 aliases and reinstalled the exact same
virtual and backing ranges before timing the first writes and a repeat.
The 256 stores thus faulted in translations for resident backing with
every mapping already granted. A separate supervisor reading the task's
`/proc/PID/stat` counted 256 minor and zero major faults in both the
normal and pregranted loops, and zero faults on the mapped repeat.

| Warm 1 MiB, µs per boot | Median | Minimum–maximum |
|---|---:|---:|
| Unmodified EL0 growth | 211.0 | 184.9–234.6 |
| Unmodified KVM growth | 22.4 | 21.4–37.0 |
| EL0 growth with the five calls timed | 217.1 | 189.6–321.9 |
| Wall time inside those five calls | 157.6 | 132.5–258.4 |
| EL0 first writes after pregrant | 49.8 | 47.8–52.3 |
| EL0 repeat with translations present | 2.0 | 1.8–2.2 |

Per round, Linux first writes cost 47.8 µs above the repeated stores at
the median. KVM also spent 20.4 µs growing above its own mapped control.
The incremental Linux first-touch cost was therefore 27.2 µs, or 14%
of the paired **instrumented** EL0–KVM gap (195.2 µs). The calls
accounted for 81% of that gap (77–87% across rounds), including time
waiting for `sv` to stop the task, install its mapping and resume it.
The remaining 8.7 µs includes signal delivery and return, runtime work,
and variation between the runs. These are independently rounded medians.
In the four-call layout the calls took 118.7 µs of 176.0 µs total.

## Appending 5,000 records

`tests.recordappend.main` uses Garden's ordinary `push` on a `buffer`.
Each 512-byte record has a changing 64-bit ID and 63 payload words.
The loop copies all 2,560,000 bytes. It checks every ID and payload word
and prints a checksum after timing. The fresh buffer already has its
eight-byte length header. Trimming resets its length and retains the header's page. Assigning a fresh buffer value resets the length and keeps the
mappings. Both compilers emitted identical C for the workload.

| Time for 5,000 records, µs, median (minimum–maximum) | EL0 | KVM |
|---|---:|---:|
| First fill | 721 (673–735) | 1,340 (1,301–1,397) |
| Refill after trim | 489 (444–537) | 98 (93–111) |
| Refill with mappings retained | 42 (39–46) | 39 (38–50) |
| 50 batches of 100, trim each batch | 3,464 (3,179–3,734) | 196 (177–294) |
| 50 batches of 100, retain mappings | 33 (32–35) | 34 (32–36) |

All five rows come from the same six alternating pairs of boots. Each
large fill times construction of one 512-byte template and 5,000 pushes.
Its preceding trim or length reset is outside the timer. Each 100-record
batch times its trim or reset, one template construction and 100 pushes.
The 50 batches reuse the same 100-record working set. In a separate
EL0 trace, refilling 5,000 records after trim needed seven stack grants.
Each of the 50 small trims required a revoke and one new grant for the
next fill. In that layout the new grant covered 254 pages and the batch
touched 12 beyond the retained header page. Retaining the mappings took
zero grant or revoke calls in both workloads.

The Mac ran macOS 27.2. The Garden guests used Linux 7.3.3, 4 KiB pages,
2 GiB and four CPUs under Virtualization.framework. EL0 used PR 250 at
`a42ee957` with nesting off. The KVM baseline used PR 248 at `005aafcb`
with nesting on. Each timed boot started with a fresh disk. Across the
12-round profile and six record pairs, thermal pressure was nominal,
die readings 36.7–41.2 °C, and one-minute load 2.65–3.67.
Run `./run.sh incognito=1 _build/tests/recordappend.g.bin` after `make`
to repeat the application workload on EL0.
