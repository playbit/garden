# 2026-12-16, Source definition search, guest latency and memory

[Finding programs](../source_plan.md#finding-programs), milestones 12–13.
[Garden VM, EL0](README.md#november-2026-mac-setups) on an M5 Max,
Darwin 27.2.0. Offscreen, network off, gateway and Source. Compare
#365 at `43b80282` with definition search on its rebase `74a36e8a`.
The rebase changed documentation only. The subsequent #365 mirror
change was integrated after timing.

Import the same copy of `src` from the baseline into a fresh store
per build, then reboot three times per build. Run the baseline first.
Time whole `garden src` subprocesses with output captured, including
startup and transport. Cold is the first query after boot. Each boot
runs `find main main` five times, the old search including references
once more (`--refs` on the new build), then `hash main tests.clicker.main`.
These are the guest Source requests used by Home, timed through the CLI.
No desktop rendering or interaction time is included.

| Operation | Samples each | Before, ms median (range) | After, ms median (range) |
|---|---:|---:|---:|
| First search | 3 | 1,450 (1,358–1,467) | 147 (145–148) |
| Search with the tree kept | 12 | 1,240 (1,211–1,347) | 5.70 (5.31–6.34) |
| Include references | 3 | 1,223 (1,211–1,293) | 1,241 (1,192–1,257) |
| Select Clicker | 3 | 41.6 (41.0–41.8) | 41.1 (40.2–41.7) |

The 254 function headings match. Computing the 26 extra lines of
references walked the resolved tree 254 times. Name search now walks
the definition table once. It still loads and verifies the tree cold.
No reference index or additional retained state is needed.

`garden_cells` reported the same Source `held_bytes` in both builds,
197,133,170 before the search and 236,979,058 after the first and
subsequent searches. This counts the cell's share including memory
objects and capability tables. It does not measure host RSS or peak
transient allocations. Source's binary changed from 937,888 to
937,856 bytes and Home's from 1,363,516 to 1,364,204 bytes.
