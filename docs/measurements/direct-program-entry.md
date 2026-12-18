# 2026-12-17, repeated starts from a prepared entry

Compare #431 (`92bab735`) with direct admission by Program
(`83a0c259`). The caller supplies the boot type in both. The second
build takes the exact entry from the handle and omits the code hash.

Apple M5 Max, macOS 27.2, 16 KiB host pages, Linux 7.3.3, 4 KiB
guest pages, four vCPUs and 2 GiB on Virtualization.framework, EL0
without nesting. Other builds shared the Mac. Timings include scheduling.

## Delayed worker

Use [the managed fixture](../../tools/lifetime-study/README.md#managed-spawns)
without counters. Run `prepare` for 17 revisions once per checkout. Alternate
three pairs of `managed` runs, each on a separate clone of that checkout's
halted preparation. In each boot, keep revision zero running and start 16
other revisions. Start revision zero 100 more times, then collect. The
table gives each boot's median time from the G spawn expression to startup
in µs. It includes the legacy caller asking for the Program on each start.

| Build | Other revisions | Repeated revision |
|---|---:|---:|
| #431 | 1,012 / 1,057 / 1,778 | 211 / 222 / 224 |
| Direct entry | 1,486 / 2,292 / 1,558 | 283 / 228 / 180 |

All six boots removed the worker from the cache before its first start.
It returned 47 in each. No unexpected refusals or compiler jobs during the
trials. The spread does not establish a timing improvement. The
[1,000-revision run](managed-selection.md#revisions-and-reuse) used
the earlier build identified there.

## Holding the Program across launches

Run `owners` once on a fresh clone with the direct build. The
[native caller](../../tools/lifetime-study/reference.c.in) starts a leaf
100 times and awaits each exit. Mean elapsed time per cycle was 942 µs
when preparing and dropping a Program each time and 531 µs when borrowing
one Program for all 100 starts. The latter excludes its initial preparation
and final drop. These intervals include child completion, unlike the
startup times above.
