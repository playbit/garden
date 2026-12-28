# 2026-12-27, checking without generating C, instructions and memory

[M5 Max host](README.md#november-2026-mac-setups). The compilers of `d33b36613`
and of this change, both built with `-O1` and the Makefile's sanitizer flags
for the tool, one after the other on a shared, loaded Mac. The load moved the
times by up to half, so compare instructions retired, which two runs agreed on
within 0.1%. The tree is `src/` at this change: 13,751 definitions, 364
programs.

| Operation | Instructions before | After | User time before | After | Peak memory before | After |
|---|---:|---:|---:|---:|---:|---:|
| `lang check src` | 137.9 G | 86.9 G | 11.2 s | 7.6 s | 119.8 MB | 94.8 MB |
| `lang assets src sys.home.session` | 7.31 G | 5.49 G | 0.57 s | 0.42 s | 116.7 MB | 92.3 MB |

## In the source graph

A host program, built with `-O2`, imports the tree into a graph in memory,
commits it, checks the commit and publishes closures, through the functions
the Source cell calls. Review checks its candidate with the same `run_tree`.

| Operation | Objects | Instructions before | After |
|---|---:|---:|---:|
| Check the commit | — | 89.9 G | 45.0 G |
| Share `sys.home.session` | 13,387 | 5.17 G | 3.66 G |
| Share `sys.fs.peer.main` | 2,181 | 1.09 G | 0.56 G |
| Share `tests.hello.main` | 42 | 5.95 M | 3.91 M |

The process peaked at 185.2 MB before and 162.9 MB after. The graph's
workspace (`graph_work_bytes`) went from 298,711,008 to 287,423,776 bytes.

## What the emitter refused

The [branches](suspending-calls.md#one-yield) at 14 levels, and `std.fs` with
[one request path](fs-request-path.md), `exchange s q ""`.

| Tree | Operation | Before | After |
|---|---|---|---|
| Branches | `lang check` | Emitter full, 1,726 M instructions, 33.4 MB | Accepted, 89.1 M, 9.4 MB |
| | `lang assets` | Emitter full, 1,718 M | Accepted, 24.1 M |
| | Share the closure, 58 objects | Emitter full, 1,439 M | Accepted, 4.3 M |
| Branches, a merge of two edits | Review in the Source cell, 3,384 bytes | Emitter full, 206 ms | Accepted, 18 ms |
| Simplified filesystem | `lang check` | Emitter full at `sys.home.session` | Accepted, 13,751 definitions, 364 programs |
| | Share `sys.home.session` | Emitter full, 5.23 G | Accepted, 3.66 G |

`lang build` still refuses the branches, since only it generates C. The review
row is one run each of [`tests/source-review.py`](../../tests/source-review.py)
in the usual Garden VM, both at `8fa5d440f`.

## The Source cell

`run_tree` and `prepare_program` no longer reach the emitter, so the linker
drops it. With `6f0e3c489` as the base, `_build/apps/source.bin` went from
3,373,352 to 3,009,864 bytes. It holds none of the emitter's 148 global
functions.
