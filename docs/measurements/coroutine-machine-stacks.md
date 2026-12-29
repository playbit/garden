# 2026-12-27, a machine stack sized for each coroutine's function, reserved memory and scheduling time

Native G gave every coroutine of a program a machine stack of one size, the
largest that any of its coroutines needs. Now each spawned function has a
size of its own, and a stack is kept for the next coroutine of that size.
The reserve for the C runtime rose from 16 to 48 KiB in the same stack of
changes, because the runtime's deepest call chain needs 45,280 bytes.
"Before" has one size for the program and 16 KiB. "After" has both changes.

Data stacks, where variable-size values lie, are separate and unchanged.

## Stacks reserved

An instrumented runtime recorded every spawn. The live coroutines are the
same before and after, so the "before" column is their number times the
program's one size.

| Workload | Coroutine stacks | Before | After |
|---|---:|---:|---:|
| Home, drawings open, idle | 5 | 2,800 KiB | 1,308 KiB |
| `sys.fs` with a project of 500 saves | 4 | 1,024 KiB | 668 KiB |
| `sys.fs` under `tests.fs_wait` | 6 | 1,536 KiB | 1,244 KiB |
| One deep coroutine, 100 small at once | 101 | 20,604 KiB | 5,436 KiB |

The compiler (`tests.compiler.scan.main`) spawns no coroutine. It runs on
the cell's main stack, which did not change.

## What single coroutines need

Frames are the bytes of the deepest call chain that the compiler finds.
Fixed is the space for arguments and a result of fixed size. Used is the
highest mark a run left on that stack, runtime calls included.

| Coroutine | Frames | Fixed | Used | Before | After |
|---|---:|---:|---:|---:|---:|
| `sys.home.desktop` | 555,424 | 224 | 95,056 | 573,440 | 606,208 |
| `sys.desktop.own` | 390,112 | 464 | 390,480 | 573,440 | 442,368 |
| `sys.home.document.keeper` | 81,680 | 16 | 61,024 | 573,440 | 131,072 |
| `sys.home.drawings.work` | 53,888 | 0 | 41,104 | 573,440 | 106,496 |
| `sys.home.drawings.forward` | 1,776 | 0 | 10,736 | 573,440 | 53,248 |
| `sys.fs.serve` | 242,176 | 192 | 216,320 | 262,144 | 294,912 |
| `sys.fs.shared.worker` | 216,448 | 16 | 89,952 | 262,144 | 266,240 |
| `sys.fs.shared.installed` | 10,272 | 64 | 11,424 | 262,144 | 61,440 |
| `sys.ap` `store.connection` | 201,360 | 6,000 | | 225,280 | 258,048 |
| `sys.ap` `link.verifying` | 58,368 | 8,480 | | 225,280 | 118,784 |
| `quic.reader` | 6,384 | 0 | | 65,536 | 57,344 |
| The mix's deep coroutine | 192,096 | 0 | 192,096 | 208,896 | 241,664 |
| The mix's small coroutine | 64 | 0 | 4,480 | 65,536 alone, 208,896 in the mix | 53,248 |

The networking programs were only compiled, so they have no "used" figure.
No run used more than its frames, fixed space and the runtime reserve.
The deepest coroutine of a program grows by the 32 KiB added to the reserve.

## Resident pages

The savings are reserved memory, which counts toward the cell's share.
Resident memory hardly changes, since a page is resident only once touched.
After the change, 324 KiB of Home's stacks had been written, 208 KiB of the
filesystem's while it opened the project, and 988 KiB of the mix's. A finished
coroutine's stack and its touched pages stay with the cell until it ends.

## What is kept, and where it costs more

A cell keeps as many stacks of a size as it had coroutines of that size at
once. In the mix, 2,000 small and 20 deep coroutines ran on 101 stacks.

A program that runs in phases can hold more than before. The test had 60
deep coroutines, each with an array of 800,000 bytes, end before 60 small
ones started.

| | 60 deep | 60 small | Total | Smallest share that works |
|---|---:|---:|---:|---:|
| Before | 46.9 MiB | reuse the deep ones' | 46.9 MiB | 50 MiB |
| With the 48 KiB reserve alone | 48.8 MiB | reuse the deep ones' | 48.8 MiB | 52 MiB |
| After | 48.8 MiB | 3.0 MiB | 51.8 MiB | 54 MiB |

The stacks are calculated from the coroutines' sizes. The shares were tried
in steps of 2 MiB.

A small coroutine does not take a larger idle stack. One that lives long
would keep the large stack from the next deep coroutine, which would then
need another.

## Scheduling

Twelve boots of each build, turn about, five rounds in each. The figures are
the median of the boots' medians, with their range.

| Per operation | Before | After |
|---|---:|---:|
| Spawn and await a small coroutine | 50.8 ns (49.4–52.2) | 51.7 ns (50.7–52.8) |
| The same for a deep one | 2,316 ns (2,287–2,344) | 2,306 ns (2,262–2,335) |
| Switch | 10.7 ns (10.6–11.2) | 10.9 ns (10.6–11.2) |
| Scrubbed small coroutine, in a program with a deep one | 3,452 ns (3,334–3,595) | 884 ns (864–911) |

A small spawn was slower in 10 of the 12 pairs, by 0.75 ns in the median. A
switch was slower in 5 of 12. A scrubbed coroutine's whole stack is erased
when it ends, so that cost follows the size.

Eight pairs of `tests/hello` measured 1,185.5 → 1,184 ns for a synchronous
round trip and 6 → 6 ns batched, medians. It is a C program without native
coroutines.

## Generated code and the compiler

| Bytes | Before | After |
|---|---:|---:|
| `sys.home.drawings.main` | 2,603,132 | 2,603,020 |
| `sys.fs.main` | 1,040,088 | 1,040,088 |
| `sys.ap.main` | 454,916 | 454,868 |
| `sys.vault.main` | 335,832 | 335,816 |
| The native compiler, built by the C path | 1,809,636 | 1,809,732 |

Building those three services, Home and the compiler took 13.9 to 14.3 s
before and 12.8 to 14.5 s after, three times each.

## Setup and limits

An Apple M4 Pro with 14 CPUs, macOS 27.2 and 16 KiB pages. The Garden VM
had Linux 7.3.3 with 4 KiB pages, four vCPUs and 2,048 MiB, with EL0 cells.
The scheduling and hello times were taken with
no CI job running. CI shared the Mac during the rest, so the build times show
no more than that they are alike. The memory figures are counts. "Before" is
main at `110805239` for the program sizes and the scheduling, and
`c6b0173b9` for `tests/hello`.

Home was idle with one drawing folder open and no client windows. Creating a
drawing fails in a natively built Home, before this change too, so no figure
covers it.
