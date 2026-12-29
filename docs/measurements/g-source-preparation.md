# 2026-12-29, source preparation in G, seconds and milliseconds

**A batch of one through the G reader took 0.72 s for Hello and 3.56 s for
Home at the median, VM start included. Through the C importer it took
4.62 s and 8.27 s in the same pairs. All 367 programs came out as the same
bytes.** The Mac was under heavy load throughout.

## Setup

Garden `a3926ca0d` with [the reader](../source-build.md#preparing-source-in-g)
on an Apple M5 Max (18 logical CPUs, macOS 27.2, 16 KiB pages). EL0, Linux
7.3.3 with 4 KiB pages, no nesting or network, and an empty disk for each
run. The control is the driver at `0666215b2`, which ran the C importer on
the Mac and sent each program's records. Both read the same `src/`: 14,050
definitions in 7.27 MB of frames. The load average was between 90 and 130,
from other builds on the Mac. Read the pairs, not the absolute times.

## Whole command

`python3 tools/native-build.py --tree src --out DIR ROOT...`, eight pairs, the
first of each pair alternating. Medians and ranges in seconds.

| Roots | C importer | G reader |
|---|---:|---:|
| `tests.hello.main` | 4.62 (3.72–6.66) | 0.72 (0.65–0.91) |
| `sys.home.main` | 8.27 (6.75–12.14) | 3.56 (2.98–5.62) |
| Hello, Home and the compiler | 8.75 (7.64–14.65) | 3.65 (2.91–5.49) |
| All 367, six jobs, two pairs | 59.5, 42.2 | 24.2, 24.8 |
| The same on the next commit | 17.3, 17.0 | 8.6, 8.9 |

## Which compiler built the reader

The runs above use a `/batch` that Clang built from emitted C, on both sides.
`/batch` built by itself is slower. Six alternating pairs on the change's
next commit, at a load average of 107, in seconds:

| Program | Clang's `/batch` | The native compiler's |
|---|---:|---:|
| `tests.hello.main` | 0.64 (0.59–0.74) | 0.88 (0.81–1.02) |
| `sys.home.main` | 2.08 (1.81–2.63) | 3.50 (3.10–4.87) |

Builds since the [retained seed](retained-seed.md) pay the second column. Its
compiler is a native build of itself.

## Preparing alone

Time in the guest, from the test cell that
[`prepare.py`](../../tests/compiler/prepare.py) uses. The native
compiler built its reader, so these are the slower kind. It had timers added between the stages. Six requests of
each kind in turn in one VM, each reading the tree again. Medians and
ranges in milliseconds. The load average was about 120.

| Tree and roots | Read the tree | Prepare the roots | Records |
|---|---:|---:|---:|
| `src`, Hello | 902 (668–1,141) | 0.7 (0.6–1.0) | 8 KB |
| `src`, the compiler | 961 (750–1,538) | 890 (797–1,239) | 2.86 MB |
| `src`, Home | 891 (747–1,588) | 1,322 (963–2,367) | 4.75 MB |
| `src`, all three | 845 (592–1,570) | 2,190 (1,703–2,836) | 7.61 MB |
| The seed's tree, `batch.main` | 158 (107–188) | 492 (369–575) | 2.93 MB |

Reading `src` for all three roots took 174 ms to find 1.62 million tokens,
360 ms to parse them, 50 ms to declare every definition and 259 ms to bind
the types that they name.

- **A root pays for what it reaches.** Hello costs nothing beyond the read.
- **An edit pays for a whole read.** Nothing is kept between commands, so a
  change of one file costs the same as the first build.
- **Roots share a read, and the definitions that they have in common.** The batch of
  367 read the tree once, in 306 ms with Clang's `/batch`, and made 115 MB of records.

## Bytes to the VM

The driver sends 7.27 MB of source once. The C importer's records were
4.75 MB for Home alone and 115 MB for all 367 programs.

## Memory

One Home, with one job, built in a VM of 768 MiB through either path. The
1,536 MiB that [failed before](native-seed.md#memory) is no longer a limit, and
that is not this change.
