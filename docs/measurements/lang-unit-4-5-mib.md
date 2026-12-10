# 2026-12-09, the compiler's unit at 4.5 MiB, its work memory and the source cell's static data

`src/` is one unit to the compiler, and the source graph reads it whole in
its full form. On `main` at `b155c533` the full forms were 45,515 bytes
under `SRC_MAX` (3,840 KiB) and 42,404 tokens under `LEX_TOKENS_MAX`
(960 Ki), and the shared textures of playbit/garden#145 add 56,083 bytes
and 10,400 tokens: 10,568 bytes past the unit. The compiler takes every
table these limits size before it starts, and the source cell holds that
as static data that `sv` charges to its slot's share at its start
([the source cell's work memory](../../apps/source.c)).

**c1** puts the unit at 4.5 MiB (4,608 KiB) and 1,152 Ki tokens, a quarter
of it as before, with the rendering buffer `OUT_MAX` twice the unit where
it was four times, and `LONG_NAMES_SLOTS` 2^18 where it was 2^17, since
4.5 MiB of names of 33 bytes or more would fill 2^17. The baseline,
**c0**, is `main` at `b155c533`. Sizes are from the compiler's own headers
on the [M5 Max host](README.md#november-2026-mac-setups) and `llvm-size`
of `_build/elf_app/apps/source.elf`; the boots are the
[Garden VM](README.md#november-2026-mac-setups) at its default 2,048 MiB.

## What `src/` reaches

Each figure is the unit read by a temporary build of `_build/lang` that
counted it: the files of `src/` as written and their full forms, which
`lang full src src/` writes and `lang/test.sh` reads back as a tree. The
graph reads the full forms. Peaks are the most of each buffer that a
`check` of the tree, `apps`, `full` and `fmt` of every file, and a
`build` and a `check` of each of the 189 programs used, and, for the
graph's text pool, a `lang graph` import of the tree into an empty store
and of the same tree with every free comment changed.

| | files as written | full forms | full forms with #145 |
|---|---:|---:|---:|
| text, bytes | 3,253,638 | 3,886,645 | 3,942,728 |
| tokens | 666,734 | 940,636 | 951,036 |
| nodes after parsing | 473,436 | 584,983 | |
| left under c0's unit, bytes / tokens | | 45,515 / 42,404 | −10,568 / 32,004 |
| left under c1's unit, bytes / tokens | | 831,947 / 239,012 | 775,864 / 228,612 |

| buffer | sized at c0 | sized at c1 | most used |
|---|---:|---:|---:|
| the rendering, `OUT_MAX` | 15,728,640 | 9,437,184 | 147,426 |
| the hasher's bodies of one graph, `HASH_BYTES_MAX` | 7,864,320 | 9,437,184 | 622,815 |
| the graph's text pool, `GRAPH_TEXT_MAX` | 15,728,640 | 18,874,368 | 3,940,818 |

No program of `src/` makes nodes of a generic type's instance yet, so the
nodes stop at the parser's. The rendering holds one file or one
definition at a time, or a listing of `list`, `show` or `find`, and the
checker's nested scopes, 8 MiB, which is why `OUT_MAX` at twice the unit
waits for a unit of 4 MiB or more. Its most used is of the renderings;
the listings were not measured. A file
of short forms whose full form passes twice the unit is refused by
`lang full`, where c0 rendered up to four times: one of 2,083,590 bytes
whose calls name a 62-byte namespace renders 9,802,786 bytes in full. A
tree with it cannot be stored either, its full forms past `SRC_MAX`. A
listing is not bounded by the unit: `find` writes a line, the referrer's
full name, for each statement that refers to the name, and a tree of
1,650,087 bytes in full form whose 60-byte-named function calls `kk ()`
150,000 times lists 10,388,903 bytes for `find kk`, which c0 prints and
c1 refuses ("does not fit 9437184 bytes"). c0 refuses such a listing too
at four times the unit.

The two other buffers keep their factors. The hasher's at the unit, a
first version of this change, refused a program that c1's limits admit:
an integer literal's body is 9 bytes, about 4.5 a token, and `fn main`
of 540,000 lines of `0` (2.16 MB, about 1.08 M tokens) failed "hash graph
exceeds 4718592 bytes" in `lang hash` and in its build, where twice the
unit hashes it. The text pool holds the source cell's 16 MiB build
buffer when no pass runs (`graph_emit_buffer`).

## The work memory

`graph_work_bytes()` and its parts, bytes.

| | c0 | c1 |
|---|---:|---:|
| the unit's tables and text (`run_unit_bytes`) | 71,979,056 | 76,501,040 |
| the checker | 27,257,680 | 28,068,688 |
| the passes of a build | 65,076,392 | 67,222,696 |
| of which the hasher | 28,590,136 | 30,163,000 |
| of which the emitter | 6,923,688 | 7,447,976 |
| the model | 22,618,204 | 25,763,932 |
| `graph_work_bytes()` | 196,630,632 | 207,255,656 |
| `WORK_BYTES` | 188 MiB | 198 MiB |
| the source cell's `.bss` | 203,071,984 | 213,557,744 |
| the binary's span, 2 MiB blocks | 97.24, 98 | 102.24, 103 |

A byte of the unit's text costs 9 bytes of tables at c1, where it cost
11: the rendering 2, the hasher 2, the text pool 4 and the text 1. A
token costs 55.4, as at c0: its token 12, a node 28, the resolver's 9,
the checker's 4.1, the stacks pass's 0.25 and two quote bytes of the
text. The emitter's 512 KiB more is the set of long names. With the
rendering at four times the unit, 4.5 MiB would have been 216,692,840
bytes, `WORK_BYTES` 207 MiB and 107 blocks, the last size at which the
largest import went in (below).

## The share and how much of it is left

Every boot in this sitting said a slot's share of RAM past its cells'
first 2 MiB and of Memory objects is 220 MiB, one of them 222. To find
what bounds the source cell, `WORK_BYTES` was padded on a build of the
first version and each size booted once with `gateway=0 source=1` and
`incognito=1`. Into it went the round trip's export of a tree of exactly
`SRC_MAX`, 4,718,592 bytes of text in six files (`lang/roundtrip.sh`,
the largest import a unit takes), then a copy of `src/` from
`git archive`. The padding is in the work memory alone, so the sizes
hold for c1.

| blocks | `WORK_BYTES` | start | the tree of `SRC_MAX` | `src/` |
|---:|---:|---|---|---|
| 103 | 198 MiB (c1) | started | imported | imported |
| 107 | 206 MiB | started | imported | imported |
| 108 | 208 MiB | started | refused, `-5` | imported |
| 109 | 210 MiB | started | refused, `-5` | refused, `-5` |
| 110 | 212 MiB | started | refused, `-5` | refused, `-5` |
| 112 | 216 MiB | refused: "RAM refused: 1 starts ... past their slot's share", init exited 1 | | |

c1 is four blocks, 8 MiB, under the last size at which the largest import
went in, five under the first at which it was refused. c0's ceiling was
not measured. The share was an eighth of the memory `sv` sees at boot.
Since playbit/garden#153 it is a half, 882 to 890 MiB on 2,048 MiB
([a share of a half](share-a-half.md)), so these sizes no longer bound the
source cell there: the c1 boots below were run again on that share.

On c1 the round trip's tree of 1,179,648 tokens imported too, and after a
fresh boot's import of `src/`, `garden src build sys.home.main` built
through the source cell.

## The compiler's output

c1 was built beside c0's compiler with a copy of `src/` from `b155c533`,
and each wrote the emitted C and the two hashes of every one of the 189
programs, the tree's `check`, `apps`, `fmt src/` and `full src/`, and
`check`, `build`, `fmt`, `full` and `hash` of each of the 309 files of
`lang/test/*.g`: 4,702 outputs with their stderr and status. c1's differ
from c0's in 43 lines of 21 programs' C: the one long name they reach,
`maxcomputeinvocationsperworkgroup` of `std.wgpu`'s limits, is in slot
196288 of 2^18 where it was in slot 65216 of 2^17, its field
`f__196288_…` where it was `f__65216_…`. Every other byte is c0's.

`tests/hello` on c1, one boot: 1,424 ns a synchronous op and 8 ns
batched, `exits=1001037`.
