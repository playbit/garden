# 2026-12-11, compiler workspace for a 9 MiB tree

The graph at `b759f212` had 342,407 bytes and 130,744 tokens left.
The limits apply to the graph's **read back** of the tree, with full
names and separators between entries. Counting mirror bytes or even
concatenating the full renderings misses that limit.

## Inputs

On the [M5 Max host and EL0 Garden VM](README.md#november-2026-mac-setups)
(macOS 27.2, 16 KiB host pages, Garden Linux 7.3.3, 4 KiB guest pages,
2,048 MiB, four vCPUs, nesting off), build `b759f212` with `gmake`.
Keep copies of the resulting tree, including the generated binary leaves.
Run from the repository root in Bash with a fresh directory under `_build`.

```sh
d=$(mktemp -d _build/capacity.XXXXXX)
cp -R src "$d/small"
cp -R src "$d/large"
for i in {0..9}; do
  mkdir "$d/large/set0$i"
  cp src/tests/{ui_library,scene_scopes,ui_edit,ui_fields,canvas,ui_canvas}.g "$d/large/set0$i/"
done
for t in small large; do
  _build/lang graph "$d/$t.store" open main mirror
  _build/lang graph "$d/$t.store" import mirror "$d/$t"
  /usr/bin/time -l _build/lang graph "$d/$t.store" check mirror
done
```

Use the enlarged compiler for the large store. Each copy adds real
definitions and programs in fresh namespaces with the same libraries.
It models growth in code more than growth in namespace count.

| Count | Small | Large |
|---|---:|---:|
| Mirror files | 493 | 553 |
| Mirror bytes | 3,665,666 | 7,207,866 |
| Stored tree in the unit, bytes | 4,376,185 | 9,245,865 |
| Tokens | 1,048,904 | 2,296,554 |
| Nodes | 651,998 | 1,417,178 |
| Model text pool, bytes | 4,422,559 | 9,308,779 |
| Namespace slots including zero | 496 | 566 |
| Definitions checked | 7,563 | 11,173 |
| Programs | 201 | 261 |
| Types / instances and blocks / call edges, slots | 8,672 / 5,836 / 32,869 | 8,832 / 13,036 / 93,389 |

For these counts, print `graph.u.src_len`, `tok_count`, `node_count`,
`ns_count` and `graph.m->text_len` before freeing work in
`lang/cmdgraph.c`. Read the checker's `type_count`, `gnode_count` and
`edge_count` immediately after `every_definition` in `run_tree`. The last
program's counts would miss the whole-tree pass. The limits on those
three tables remain 65,536, 65,536 and 262,144. A tree of small files
can reach the 1,024 namespace slots first.

## Memory

**Fixed** doubles the old text and token limits, with 2^19 long-name
slots, a 16 MiB framed mirror and `WORK_BYTES` rounded up to 302 MiB.
**Growing** uses the same limits with 13.5 MiB of rendering space
(one editable unit), a 27 MiB model text pool (a tree, edits and names)
and a variable end to the arena. Both buffers still have explicit
overflow diagnostics. Sizes below are bytes.

| Measurement | Baseline | Fixed | Growing |
|---|---:|---:|---:|
| `run_unit_bytes()` | 76,501,040 | 150,818,864 | 146,100,272 |
| `sizeof(struct checker)` | 28,068,720 | 32,934,768 | 32,934,768 |
| `run_pass_bytes(RUN_BUILD)`, including hasher | 67,222,696 | 78,003,368 | 78,003,368 |
| `sizeof(struct graph_model)` | 25,763,932 | 44,638,300 | 35,201,116 |
| `graph_work_bytes()`, maximum including buffers and index | 207,255,688 | 316,094,600 | 301,938,832 |
| Graph workspace at startup | 207,618,048 | 316,669,952 | 193,411,216 before page rounding |
| Source ELF BSS (`llvm-size _build/elf_app/apps/source.elf`) | 213,590,304 | 322,642,208 | 5,972,288 |
| Host graph check peak RSS, small | 113,410,048 | 115,261,440 | 114,982,912 |
| Host graph check peak RSS, large | exceeds limits | 198,590,464 | 198,393,856 |

RSS includes the store. The host allocates the maximum once and touches
a subset. The source cell pays for RAM in whole units. Its ELF size alone
would miss the initial `graph_work_start()` run and all subsequent growth.

The tree's names, tokens and nodes stay live together. Resolution rewrites
qualified names and the graph verifies stored identities against the
resolved definitions. An edit must survive a second read before publication.
Whole-tree checking visits all definitions together, then checks each
program and each remaining root with reused scratch. Splitting files into
independent checks would lose cross-file resolution and the single report
of a shared type error. The app index survives those checks. Edit and
merge scratch already share the passes' space.

```mermaid
flowchart LR
  A["Edit tests.hello.main"] -->|text| B["Graph model"]
  B -->|all files| C["Tokens"]
  C -->|actual count| D["Resolution tables and syntax nodes"]
  D --> E["Whole-tree check and commit"]
  D --> F["Build hello and its dependencies"]
  G["Cell page pool"] -->|extend in place| C
  G -->|extend in place| D
```

Each token takes 12 bytes plus 6 for its definition and local indices.
Those indices follow the tokens actually lexed. Nodes follow the indices
in batches of 65,536 × 28 bytes. The checker also appends nodes for
generic fields. Addresses stay stable and the largest prefix used remains
backed for the cell's lifetime. A sparse data stack trial instead started
at 8 MiB and held 406.9 MiB after the small build and 721.5 MiB after
the large one. Backing and the supervisor's charges for stack aliases
made it more expensive than even the fixed arena.

## Cost in Garden

Make a fresh copy of each input without `.base` for each run. With the
gateway at `b759f212` use a fresh instance name and this sequence.
On a build with the G gateway use `gateway.g.bin` in its place. Compare
the files after import with the input, and after export with that tree
plus `capacity.g`. The CLI's import includes publication and a mirror refresh.

```sh
n=capacity$$
g=_build/garden
$g boot -n "$n" offscreen=1 incognito=1 service=0 gateway=0 source=1 \
  _build/apps/gateway.bin _build/apps/source.bin
$g cells -n "$n"
$g src -n "$n" import "$d/large"
$g src -n "$n" hash main
$g src -n "$n" list main tests.hello
$g src -n "$n" show main tests.hello.main
$g src -n "$n" hash main tests.hello.main
$g src -n "$n" open main edit
echo 'fn answer -> int = 42' | $g src -n "$n" put edit capacity
$g src -n "$n" check edit
$g src -n "$n" commit edit 'add answer'
$g src -n "$n" export main "$d/output"
$g src -n "$n" build tests.hello.main
$g cells -n "$n"
$g halt -n "$n"
```

The source cell's share held, in MiB, from `garden cells` before the
first operation and after import, commit and build. All three later
readings agreed. The largest run kept 40 MiB less than fixed doubling.
To measure the import peak, repeat the first piece of an import after
the arena reaches that size. Use `send_piece` from `tests/source-import.py`
with offset zero, 32 zero digest bytes and 12 bytes of data. Give it the
actual framed length (3,680,248 or 7,224,088 bytes) and sample again before
the next piece. This holds the same temporary buffer as the publishing
import. Garden charges those objects in whole 2 MiB blocks. The combined
charges for growing are measured, the other two columns add the same block
cost to their fixed charge.

| | Baseline | Fixed | Growing |
|---|---:|---:|---:|
| Startup | 206 | 310 | 192 |
| Small, retained | 206 | 310 | 228 |
| Small with import | 210 | 314 | 232 |
| Large, retained | exceeds limits | 310 | 270 |
| Large with import | exceeds limits | 318 | 278 |

Elapsed milliseconds around one CLI invocation per operation, with a
monotonic clock. The list reads the tree and the following show reuses it.
These are costs from individual boots on a shared host. They include CLI
and VM scheduling, and do not establish a speed difference.

| Operation | Small baseline | Small growing | Large fixed | Large growing |
|---|---:|---:|---:|---:|
| Import | 3,974 | 4,339 | 8,316 | 8,337 |
| List | 142 | 176 | 277 | 298 |
| Show | 9 | 12 | 8 | 9 |
| Hash definition | 51 | 52 | 82 | 96 |
| Put | 353 | 419 | 650 | 754 |
| Check | 2,174 | 2,617 | 3,805 | 5,112 |
| Commit | 2,395 | 2,939 | 4,469 | 5,897 |
| Export | 895 | 1,324 | 1,845 | 2,083 |
| Build | 1,081 | 1,127 | 1,489 | 1,834 |

To separate the compiler from the guest and the port, rotate the order
of the host tools for three runs of `graph STORE check mirror` on each
saved store. Median user CPU seconds (child user time, same UBSan build
flags and counters) were 2.86 baseline, 3.25 fixed and 3.10 growing for
small, and 6.61 fixed and 6.48 growing for large. The large growing runs
ranged from 6.37 to 6.62 s.
