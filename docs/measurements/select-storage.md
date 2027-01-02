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

The deepest chain of calls in the runtime itself goes from 45,248 to 45,264
bytes of the 49,152 reserved for it.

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

## With records in tables that grow

Main then put the records in [tables that grow](native-record-tables.md) and
began to [release without recursion](iterative-drop.md). The same change was
measured again on main at `ab9ec133f`.

| Bytes | Before | After |
|---|---:|---:|
| `struct task` | 1,552 | 536 |
| The records of 1,000 waiting tasks, from that size | 1,552,000 | 536,000 |
| `coro.o`, zeroed data | 235,909 | 231,845 |
| `coro.o`, code and constants | 56,871 | 56,587 |
| Deepest chain of calls in the runtime, of 24,576 reserved | 20,944 | 20,992 |
| Home's stacks, 14 spawned functions | 1,449,984 | 1,449,984 |
| The filesystem service's stacks, 5 spawned functions | 663,552 | 663,552 |
| The deepest chain of the compiler | 711,584 | 711,584 |
| 360 test programs, together | | −88,720 |

Every record after the first three is now memory that a program takes when
its tasks are many, so the saving grows with them. The frames of Home and
the filesystem grow by the same amounts as above.

Twelve pairs, turn about, at a load of 96 to 139. Nanoseconds, medians.

| | Before | After | Slower in |
|---|---:|---:|---:|
| Waits, plain receive | 57.7 (54.7–62.3) | 59.1 (54.0–63.5) | 6 of 12 |
| Waits, `select` of 2 | 80.7 (72.8–84.8) | 79.3 (74.8–86.0) | 6 of 12 |
| Waits, `select` of 32 | 310.2 (301.0–357.1) | 316.7 (287.9–377.2) | 7 of 12 |
| Ready, plain receive | 19.4 (18.2–21.1) | 19.1 (17.0–20.7) | 4 of 12 |
| Ready, `select` of 2 | 29.9 (28.5–33.3) | 29.9 (27.5–33.3) | 5 of 12 |
| Ready, `select` of 32 | 225.3 (216.2–259.0) | 225.3 (207.0–255.2) | 6 of 12 |
| `tests/hello`, synchronous | 1,269 (1,228–1,373) | 1,280.5 (1,229–1,423) | 6 of 12 |
| `tests/hello`, batched | 7 (6–8) | 7 (6–8) | 2 of 12 |

## Setup and limits

The [usual M5 Max](README.md#the-usual-machine) with macOS 27.3, EL0 cells. Other
builds and VMs ran all the time, at a load of about 160 on 18 CPUs. Sizes
do not depend on it. The times are good for the comparison only.
