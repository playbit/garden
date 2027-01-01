# 2026-12-31, stored source by program, tokens and files

On `2414b60b8`, Hello reached 887 tokens. Even taking the entire
contents of its two files gives only 1,482 of Garden's 2,367,471 tokens.
For Home's session the corresponding counts are 797,487 and 838,081.
This motivates [parsing whole files as needed](../source-build.md#load-namespaces-on-demand).

| Root | Logical files | Tokens in closure | Tokens in complete containing files |
|---|---:|---:|---:|
| `tests.hello.main` | 2 | 887 | 1,482 |
| `tests.tree.main` | 2 | 1,128 | 1,767 |
| `sketch.main` | 29 | 70,357 | 146,924 |
| `sketch.open_file` | 32 | 73,657 | 161,133 |
| `sys.compiler.guest.compile_job` | 51 | 558,134 | 641,725 |
| `sys.home.main` | 190 | 766,082 | 825,563 |
| `sys.home.session` | 198 | 797,487 | 838,081 |
| Whole graph | 702 | 2,367,471 | 2,367,471 |

These counts describe stored full forms. An actual directory reader
may need other files to decide which names are visible. Measure those
reads, elapsed time and peak memory separately in the experiment.

## Method

One deterministic count per root on the Mac host (M5 Max, macOS 27.2,
16 KiB pages). No guest. After `gmake`, copy `src/` to a temporary
directory. Use `_build/lang graph` to open a session on a fresh store,
import the copy and commit to main. In a temporary host probe linked
like [measure-preparation](../../tools/measure-preparation.c), open that
store and call `graph_tree` on main.

1. Record `g.u.tok_count`. For each file save its path and subtract
   `tok_first` from the next file's `tok_first`, using the unit token
   count as the final end. This includes implicit semicolons and file ends.
2. Copy each root's 32 bytes from `graph_model_source` before reusing
   the graph's work memory. In a fresh `graph_begin` and `graph_end`
   pair per root, require `share_walk` to return `SHARE_OK`.
3. Read `g.u.file_count` and `g.u.tok_count` for the verified closure.
   Sum the saved whole-file counts for the paths it contains. Every
   path matched. The largest whole file was `sys/compiler/ssa/source.g`
   at 156,278 tokens.

The complete unit had 9,232,743 text bytes and 1,469,609 nodes.
With 12-byte tokens and 28-byte nodes these three arrays account for
about 75 MiB. The C unit's `run_unit_bytes()` was 162,091,056 bytes of
capacity. Neither figure measures resident memory.
