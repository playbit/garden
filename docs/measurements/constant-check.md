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
| Data stacks, of 64 | 63 |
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
| Its own cell from the editor's binary | about the same | refused, 68 stacks | |
| [A smaller walk](checked-scalars.md) of scalar expressions | 310,336 bytes | no, only files of constants | 62 µs warm, 339 µs cold |

The first row costs a second binary and about a millisecond, which is
6 to 8% of a frame at 60 Hz. It also keeps the editor's window and
unsaved draft when a check faults or takes seconds. A cell has one
thread and a fault ends all of it, so the second and last rows lose that
whatever the stacks allow. The second also leaves no stacks for a window.

The third is a cell too and would keep the draft as safely, with one
binary in place of two. The compiler refuses it. The check asks for 62
there and the kit's six globals take slots in every cell of the binary.
It is the row to try again first when that changes. The
last repeats part of the expression checker. The trial's rows are for a
35-byte file on the same Mac model, with nothing started for each check.

## The same check beside a window

Today's [data stack placement](../lang_plan.md#data-stacks-for-live-values)
decides rows two and three before their merits can be compared. This is
the smallest case. The check has returned before the window opens.

```g
fn check = {
  var rows = buffer sys.compiler.constants.Constant
  sys.compiler.constants.inspect "" rows
  print rows.len "\n"
}

fn window startup std.start.Grants = {
  var grants = startup
  var w = std.ui.window (ref grants)
  std.ui.frame (ref w) { std.ui.label "x" 0 14 false }
}

fn both startup std.start.Grants = {
  check ()
  window startup
}
```

Save it as `tests/one_cell.g` in a disposable copy of `src` and run
`_build/lang check COPY tests.one_cell.both`, then the other two.

| Definition | Stacks |
|---|--:|
| `check` | 63 |
| `window` | 16 |
| `both` | refused, `E026` at 69 of 64 |
| `window`, with the check in a `spawn cell` | refused, `E026` at 68 of 64 |

The counts are of `c2d905eb7` with this change. In the check, 26 are `check_root`'s own buffers and 10 `check_unit`'s.
When slots follow live values, measure the second and third rows again in
a real editor. Count bytes, resident memory and the longest check that a person
would wait for, and weigh them against what a fault would cost.

## Setup

Garden at `deb1d5362`, Apple M4 Pro Mac mini with 48 GiB, macOS 27.2, 16 KiB host pages, no
nesting. Garden Linux 7.3.3 with 4 KiB pages, four vCPUs, an incognito
store and the program preloaded. The one-minute load was 7.10 before and
after on a shared Mac. Run [`tests.compiler.constants_time`](../../src/tests/compiler/constants_time.g).
