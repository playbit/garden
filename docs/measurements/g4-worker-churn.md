# 2026-12-14, offline G4 worker throughput and memory

Three boots each ran **2,048 ordinary workers** at a median 3,612
workers/s. At most three cells ran at once, including the G first cell
and `#system`. One slot served every worker. The root's share returned
to 3,303,955 bytes at every idle checkpoint with the early Cell retained.

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages.
Virtualization.framework, four vCPUs, 2 GiB RAM, Linux 7.3.3 with
4 KiB guest pages, EL0 cells, no nesting. Base `850d5158`.
Run `python3 tests/bootstrap.py` after `gmake`. The three trial boots
use the same disposable 512 MiB disk with the network and compiler off,
`cells=12` and a 64 MiB budget for the independently started root.

| Boot | Four batches, ms | Ordinary workers/s |
|---|---:|---:|
| 1 | 567.001 | 3,612 |
| 2 | 536.237 | 3,819 |
| 3 | 633.912 | 3,231 |

The [first cell](../../tests/fixtures/bootstrap/first.g) starts its
monotonic clock after inspecting the early result at incarnation 2.
It stops after the last batch's inspection. Each batch includes one
drop of a live worker, one deliberate fault and 512 ordinary starts
and waits. The rate counts just the ordinary workers. Elapsed time
includes stops, faults, checkpoint messages, inspections and console
output. It excludes catalog installation, the program child, the
early worker and collection of its result.

The [root](../../tests/fixtures/bootstrap/staged/system.g) waits at each
checkpoint on its own boot Channel. `INSTANCE_INSPECT` lists slots
that have run, including free slots. Every snapshot returned the
same three records. The worker slot reached incarnations 516, 1,030,
1,544 and 2,058 at the ends of the batches.

The root's `sys_inspect_cell.held` includes its children, RAM and
objects charged to its share. With the blocked worker and both
test Channels live, it held 6,590,644 bytes at all four samples per
boot. Immediately after each stop and after each batch it held
3,303,955 bytes, matching the first sample. These are checkpoint
charges. They exclude host memory outside the share and do not
measure transient peaks between samples.
