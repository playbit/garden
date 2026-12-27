# 2026-12-26, checking a file's constants in a program of its own, µs and bytes

**An editor waits 1.0 ms for a file with one constant and 1.4 ms for 2.8 KB
with eight.** That covers copying the text, starting the program, the
check, every row and the program's end. Between checks nothing stays in
memory. The editor links no compiler code.

| File | Bytes | Constants | Median | p95 | Longest |
|---|--:|--:|--:|--:|--:|
| `const FONT_SIZE int = 14` | 25 | 1 | 1,030 µs | 1,245 µs | 2,270 µs |
| Eight constants and forty functions | 2,792 | 8 | 1,394 µs | 1,497 µs | 2,619 µs |

Three runs of 200 checks per row. The median and p95 are those of the
middle run, the longest is of all 600.

## What it takes

| | |
|---|--:|
| [`sys.compiler.constants.main`](../../src/sys/compiler/constants.g), linked | 1,062,276 bytes |
| Compiler functions its check reaches | 641 |
| Data stacks held at most, of 64 | 57 to 60 |
| Resident at exit, its own | 1,691,648 to 1,724,416 bytes |
| Resident at exit, of the binary | 1,060,864 bytes |
| The test's caller, linked | 94,316 bytes |

Resident bytes come from the [exit samples](../../tools/checked-scalars/README.md)
of the frontend trial, over 200 checks of each file. They leave out the
request's Memory of one page and peak scratch that was given back.

Each constant is checked with what it reaches, so a file of constants
costs more than its size says. In the review of this change 2,000
independent constants took 0.3 to 0.4 s, and one chain of 2,350 in 64 KB,
the largest text it takes, took 12 s.

## Where else the check could go

| Placement | Editor grows by | Accepts a file with functions | Wait |
|---|--:|---|--:|
| **Its own program for each text** | a spawn and a channel | yes | 1.0 to 1.4 ms |
| [In the caller](checked-scalars.md) | 993,528 bytes, 61 stacks | only if the editor keeps to three | 83 µs warm, 676 µs cold |
| Its own cell from the editor's binary | about the same | yes, with 61 to 64 stacks held | not measured |
| [A smaller walk](checked-scalars.md) of scalar expressions | 310,336 bytes | no, only files of constants | 62 µs warm, 339 µs cold |

The first row costs a second binary and about a millisecond, which is
6 to 8% of a frame at 60 Hz. It also keeps the editor's window and
unsaved draft when a check faults or takes seconds. A cell has one
thread and a fault ends all of it, so the second and last rows lose that
whatever the stacks allow. The second also leaves few stacks for a window.

The third is a cell too and would keep the draft as safely, with one
binary in place of two. It is the row to try again first once the check
holds fewer stacks. The last repeats part of the expression checker.
The trial's rows are for a 35-byte file on the same Mac model, with nothing started for each check.

## The same check beside a window

At `c2d905eb7` with this change the compiler reserved stacks for a whole
program. The check needed 63 of 64, so it refused one that also opened a
window. Now [a value takes its stack when it is made](../stacks.md#5-which-stack-a-value-takes)
and the compiler accepts both. The check held 57 to 60 at most, and 61 to
64 in a cell of the editor's binary. One more there would end the
check without an answer.

## Setup

Garden at `deb1d5362`, Apple M4 Pro Mac mini with 48 GiB, macOS 27.2, 16 KiB host pages, no
nesting. Garden Linux 7.3.3 with 4 KiB pages, four vCPUs, an incognito
store and the program preloaded. The one-minute load was 7.10 before and
after on a shared Mac. Run [`tests.compiler.constants_time`](../../src/tests/compiler/constants_time.g).
