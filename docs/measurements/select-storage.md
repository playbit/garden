# 2027-01-01, room for a select's cases in its own frame, bytes of a coroutine record

In native G every coroutine record held 32 offers of 32 bytes, for the
largest `select` there can be. Now the compiler reserves room for the cases
of each `select` in the frame of the function that runs it, 48 bytes a case.
A plain send or receive keeps its one offer in the runtime's frame.

"Before" is main at `f1002f8fb`. "After" is this change on top of it.

## The records

| Bytes | Before | After |
|---|---:|---:|
| `struct task` | 1,488 | 472 |
| All 129 records, in every cell that uses the runtime | 191,952 | 60,888 |
| `coro.o`, zeroed data | 429,225 | 298,161 |
| `coro.o`, code and constants | 52,745 | 52,897 |

No array of the runtime has a length that depends on the largest `select`.
`FN_PARAMS_MAX` is left in one place, the check of the count that
`app_select_start` is given.

What Bedrock charges a cell is the same. It backs a cell's RAM in blocks of
2 MiB, and the 128 KiB saved lie in the first one. Home held 127.7 MiB on
its first screen before and after, and the filesystem service 25.6 MiB, in two boots each.

## Frames

An instrumented compiler printed the frame of each function, the deepest
chain of calls below it and the stack of each spawned function.

| | Functions | That run a `select` | Their frames together | Coroutines spawned | Their stacks, before and after |
|---|---:|---:|---:|---:|---:|
| `sys.home.main` | 2,467 | 47 | +5,424 B | 14 functions | 1,794,048 B |
| `sys.fs.main` | 647 | 9 | +768 B | 5 functions | 786,432 B |
| The compiler, `compile_job` | 1,420 | 0 | 0 | none | |

Only functions that run a `select` grew. The largest is `sys.home.serve`,
by 1,632 bytes for its 34 cases. Stacks are rounded up to 4 KiB, and none
crossed a step. The deepest chain of the compiler stays at 711,584 bytes.
Home's goes from 577,824 to 579,696 bytes.

| Frame, bytes | Before | After |
|---|---:|---:|
| A coroutine that only sends, `select_frames.later` | 32 | 32 |
| Two cases, `select_frames.report` | 160 | 256 |
| 32 cases, `select_frames.wide` | 2,416 | 3,952 |

The deepest chain of calls in the runtime itself stays at 45,248 bytes of
the 48 KiB reserved for it. `park` and `app_wait_until` are not on it.

## Time

`select_bench` has a coroutine that receives a number, plainly or as the
last case of a `select`, and sends it back. "Ready" sends to a buffer of
one and receives from it without waiting. 16 boots of each build turn
about, the least of 15 rounds of 10,000 in each. Nanoseconds a turn,
medians and ranges of the boots.

| | Before | After | Slower in |
|---|---:|---:|---:|
| Waits, plain receive | 60.9 (58.3–64.8) | 61.3 (59.4–63.6) | 9 of 16 |
| Waits, `select` of 2 | 83.1 (80.5–88.5) | 82.5 (80.2–86.5) | 4 of 16 |
| Waits, `select` of 32 | 338.1 (325.7–359.4) | 334.9 (323.9–352.4) | 3 of 16 |
| Ready, plain receive | 20.4 (19.6–21.9) | 19.9 (19.1–20.5) | 2 of 16 |
| Ready, `select` of 2 | 33.4 (31.6–36.0) | 32.5 (31.6–34.1) | 5 of 16 |
| Ready, `select` of 32 | 238.8 (231.6–264.5) | 234.4 (228.0–243.5) | 1 of 16 |

A first version let Clang inline `park`, with its offer, into `app_recv`.
A receive that did not wait then took 0.8 ns longer in 16 of 16 pairs.
Keeping `park` out of line removed that.

`tests/hello` is a C program without the scheduler. In the same 16 pairs it
took 1,603 → 1,601 ns for a synchronous round trip and 8.5 → 9 ns batched,
medians, with single boots up to 2,983 ns.

## Programs

453 programs of Garden and its tests lost 144,224 bytes in all, 0.1%, since
the runtime has one copy of `park` where it had several. Home lost 128 B and
the filesystem service 352 B. The batch compiler, which runs a `select`
itself, grew by 624 B to 2,512,492.

## Setup and limits

The [usual M5 Max](README.md#the-usual-machine) with macOS 27.3, EL0 cells. Other
builds and VMs ran all the time, at a load of about 160 on 18 CPUs. Sizes
do not depend on it. The times are good for the comparison only.
