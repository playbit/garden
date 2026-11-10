# 2026-11-07, lang B1, data stacks in the cell runtime

The cell runtime maps the pages of a program's data stacks itself, on
the first touch, from a pool of its free RAM: a translation fault inside
a declared stack's GiB is handled in `cell/vectors.S` and `cell/stack.c`
and the instruction retries, and every other exception still ends the
cell (docs/stacks.md; docs/lang_plan.md B1). The vectors and the stage-1
tables changed under every app, so every app ran again. Same machine and
image as M3: Apple M5 Max, macOS 27.2, the Garden image under
Virtualization.framework with nested virtualization, our kernel with
4 KiB pages and `thp_anon=2M:always` from `run.sh`; `CNTFRQ_EL0` is
24 MHz, so one tick is 41.7 ns and a per-page number is an average.
`apps/stack` takes the stack numbers, three boots; `apps/hello` three
boots before, at main's tip, and three after, same image.

| Measurement | Result |
|---|---|
| one page-in, the fault alone: 4,096 pages of stack 1 touched one byte each, on RAM the cell had touched (the same pages after a trim) | 10,517, 10,782 and 10,631 ticks: 106, 109 and 108 ns per page; the slowest page 375, 5,833 and 458 ns |
| the same, on RAM the cell had never touched: the host's first touch too | 239,379, 238,680 and 232,099 ticks: 2,435, 2,427 and 2,361 ns per page; the slowest 749, 752 and 746 µs; 9, 11 and 9 pages over 10 µs; 1,993, 2,061 and 1,847 pages between 1 and 10 µs |
| growing by 1 MiB on one stack, 256 page-ins, warm RAM | 552, 555 and 528 ticks: 23.0, 23.1 and 22.0 µs; the same 256 pages touched once mapped, 1.8 and 1.9 µs |
| trim of 4,096 pages and 8 level-3 tables, with a TLBI per page | 12,593, 12,162 and 12,069 ticks: 525, 507 and 503 µs, 124 ns per page |
| the timer: two `cell_ticks` back to back; a mapped page touched between two | 0 to 1 tick; 1 to 2 ticks |
| the pool with `apps/stack`'s image (50,364 bytes) | 15,949 pages, 62.3 MiB; a scratch cell that fills stack 0 until the pool is empty got 15,918 pages and 31 tables, then `cell: stack 0: the pool is empty at byte 65200128` and the fault record, FAR at that byte |
| `apps/stack`'s checks | 1 MiB on stack 0 and a page on stack 1 written and read back, 259 pages taken; trim to a page gave 255 back and kept the page's words; regrowth took 255 and read back; 76 exits, 16 ms wall |
| `apps/guard` | `fault: data abort, current EL`, `esr=0x96000045` (a write, translation fault at level 1), `far=0x140000000`, ELR at the store; the run ends |
| `apps/hello` before: 45,233 bytes | 30,790, 29,243 and 30,004 ns per sync round trip; 32, 32 and 37 ns batched; 1,001,035 exits |
| `apps/hello` after: 49,337 bytes | 29,029, 29,987 and 29,430 ns per sync round trip; 31, 31 and 31 ns batched; 1,001,035 exits |
| `apps/hello.g` after | 28,975 ns per sync round trip, 31 ns batched, 1,001,035 exits |
| `apps/ping` with `apps/pong` | 102,516 ns per round trip |
| `apps/fault`, `apps/memory`, `apps/wait`, `apps/channel` with `apps/wait`, `apps/readonly`, `apps/idregs`, `apps/space`, `apps/counter` (twice, two in one boot, `fork=1`), `apps/uncommitted` (twice), `apps/board`, `apps/race` with `apps/writer` and alone, `apps/panic.g` | unchanged: the same lines, records and exit counts as M3 |

A page-in inside the cell is about 108 ns, 2.6 ticks: the exception,
the classification, twenty registers saved and restored, the C that
takes a page off the pool and writes the descriptor, the `dsb` and the
`eret`. Growing by 1 MiB on warm RAM is 23 µs, against 2 µs to touch
the same 256 pages once mapped. On RAM the cell has never touched the
page-in is 4% of the cost: 2.4 µs per page on average, of which the
cell's handler is 0.1. The rest is the host's, and it has two parts.
Nine of 4,096 pages, one per 2 MiB block plus a straggler, take about
750 µs each: the stage-2 fault KVM resolves by backing the block with a
huge page it zeroes, under a nested host, where the outer hypervisor
takes its own faults on the zeroing. And about every second page takes
1 to 10 µs, 1.7 µs on average: the outer hypervisor's own lazy backing
of the VM's memory, at a granule the cell cannot see. One nested fault
at KVM's level covers 2 MiB, as M2 step 9 found; the outer host's does
not. `sv` pre-populating the RAM memslot would move these costs to the
cell's creation, about 40 ms for 64 MiB most cells never touch, and
remove none of them, so `sv` is unchanged. `SYS_DATA_STACK_PAGES_PER_FAULT`
stays 1: the page-in is a twentieth of what a fresh page costs anyway,
a value of a hundred bytes takes one page and not four, and the number
to revisit is A5's, where the fill of a `vec byte` is in the
measurement with the faults. The trim is 124 ns per page, mostly the
TLBI by VA each page gets. hello is within noise, with the same exit
count: the fast path adds two system-register writes and three compares
before the record path, which hello never takes, and the image is 4 KiB
larger, the page-in's code and the alignment of the tables after it.
