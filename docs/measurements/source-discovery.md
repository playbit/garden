# 2026-12-16, Source discovery, browsing and launch

Milestone 12, [application discovery](../source.md#11-apps-what-a-person-or-an-agent-can-pick).
M5 Max, arm64 macOS 27.2, Darwin 27.2.0, 16 KiB pages.
Compare the indexed build at `b6216d59` with discovery on `f935ca56`.
Use the same six records in `src` (8,567 definitions and 256 programs).
Times are milliseconds, median (range) for repeated trials.

## Host graph operations

Use one copy of the indexed store. Rotate the index, the
[study prototype](source-commit.md) and the new implementation five
times. Each starts a fresh process. Time inside the graph operation,
excluding opening the store, with trapping UBSan and counters as in the
study. Each new process for discovery browses four times then selects
`tests.clicker.APP` four times, keeping the graph attached.

| Operation | Parses | Binding edges verified | Semantic checks | Definitions entering check | ms |
|---|---:|---:|---:|---:|---:|
| Read derived index | 0 | 0 | 0 | 0 | 0.040 (0.035–0.048) |
| Recheck six records on demand | 2 | 39,092 | 6 | 4,394 | 266 (258–275) |
| Browse cold | 1 | 39,092 | 0 | 0 | 166 (165–175) |
| Browse again, 15 samples | 0 | 0 | 0 | 0 | 0.020 (0.019–0.054) |
| Select after browsing, 20 samples | 1 | 0 | 1 | 85 | 49.6 (46.1–54.3) |

The earlier single 528 ms run had a concurrent build. Compare work
counts and timings within this run. A cold browse still reads and
verifies the full tree. Repeats scan definitions, sort matching names
and print source from the existing resolved unit. Selection rebuilds
the unit from the kept model and checks the selected record's closure.
A new root or loss of that model costs another tree read. No operation
stores the result. The closure walk needs 1,310,728 bytes of scratch
in place of the index's 4,456,456 bytes, saving 3 MiB of address space.

## Instance

[Garden VM, EL0](README.md#november-2026-mac-setups), offscreen,
network off, compositor, gateway, Source and GPU. Import a copy of
`src` into a fresh store, halt and boot on that store before timing.
One run per build, indexed first. Time whole Mac commands including
startup and transport. Each row follows the previous row.

| Command | Indexed first | Indexed repeats | Discovery first | Discovery repeats |
|---|---:|---:|---:|---:|
| `garden src apps main`, 5 repeats | 8.23 | 7.45 (6.90–8.05) | 154 | 5.81 (5.15–9.76) |
| Check Clicker, 3 repeats | 219 | 48.2 (46.5–48.4) | 41.2 | 42.0 (41.9–42.7) |
| `garden start <hash> chosen client` through first frame, 3 replacements | 1,791 | 33.3 (31.7–34.5) | 1,346 | 32.9 (32.0–33.6) |
| `garden_apps` with instance, 3 repeats | 458 | 447 (441–449) | 136 | 9.09 (8.82–10.3) |

The old CLI already had a hash after listing, so it could skip selection.
For comparison its check row explicitly ran `src hash main tests.clicker.main`.
The new command was `src apps main tests.clicker.APP`. Both gave the
same code hash. The old MCP listing also asked for a named hash per
record. The new one makes one request and defers SDK trailer verification
to selection. Each MCP call started a fresh server against the same guest.

Cold browsing pays for verified source and selection takes a separate
turn. The first launch includes a guest build. The launch path is unchanged
and these single misses establish no speedup. Hash lookup on a miss can
still check the whole tree to find a matching function.
