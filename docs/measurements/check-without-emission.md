# 2026-12-27, checking without generating C, instructions and memory

[M5 Max host](README.md#november-2026-mac-setups). The compilers of `8fa5d440f`
and of this change, both built with `-O1` and the Makefile's sanitizer flags
for the tool, one after the other on a shared Mac. The load moved the times by
up to a third, so compare instructions retired, which two runs agreed on within
0.1%. The tree is `src/` at this change: 13,726 definitions, 363 programs.

| Operation | Instructions before | After | User time before | After | Peak memory before | After |
|---|---:|---:|---:|---:|---:|---:|
| `lang check src` | 137.7 G | 85.9 G | 8.2 s | 6.0 s | 118.1 MB | 93.4 MB |
| `lang assets src sys.home.session` | 7.31 G* | 5.33 G | 0.51 s* | 0.38 s | 115.2 MB* | 91.0 MB |

Rows marked * are of the [simplified filesystem](private-arguments.md#filesystem-calls),
where the old command stopped with the emitter full.

## In the source graph

A host program imports the tree into a graph in memory, commits it, checks the
commit and publishes closures, through the functions the Source cell calls.
Review checks its candidate with the same `run_tree`.

| Operation | Objects | Instructions before | After |
|---|---:|---:|---:|
| Check the commit | — | 95.6 G | 49.8 G |
| Share `sys.home.session` | 13,374 | 5.76 G | 4.21 G |
| Share `sys.fs.peer.main` | 2,184 | 1.19 G | 0.64 G |
| Share `tests.hello.main` | 42 | 6.56 M | 4.52 M |

The process peaked at 185.1 MB before and 162.8 MB after. The graph's
workspace (`graph_work_bytes`) went from 298,711,008 to 287,423,776 bytes.

## What the emitter refused

The [branches](suspending-calls.md#one-yield) at 14 levels, and `std.fs` with
one request path.

| Tree | Operation | Before | After |
|---|---|---|---|
| Branches | `lang check` | Emitter full, 1,720 M instructions, 32.0 MB | Accepted, 83.7 M, 8.2 MB |
| | `lang assets` | Emitter full, 1,718 M | Accepted, 23.8 M |
| | Share the closure, 58 objects | Emitter full, 1,473 M | Accepted, 4.9 M |
| Simplified filesystem | `lang check` | Emitter full at `sys.home.session` | Accepted, 13,726 definitions, 363 programs |
| | Share `sys.home.session` | Emitter full, 5.81 G | Accepted, 4.21 G |
| Branches, a merge of two edits | Review in the Source cell, 3,384 bytes | Emitter full, 206 ms | Accepted, 18 ms |

`lang build` still refuses the branches, since only it generates C. The review
rows are one run each of [`tests/source-review.py`](../../tests/source-review.py)
in the usual Garden VM. Its three comparisons of a 1.4 MB project took 335 to
360 ms before and 310 to 320 ms after, on a loaded Mac.

## The Source cell

`run_tree` and `prepare_program` no longer reach the emitter, so the linker
drops it. `_build/apps/source.bin` went from 3,355,704 to 2,989,896 bytes and
holds none of the emitter's 149 global functions.
