# 2026-12-27, one copy for an argument its callee writes, ns per call

Native G on base `975ba4da1`, and the C path on `5f0aaab5d`, on the M5 Max
host with 2,048 MiB in the [Garden VM](README.md#november-2026-mac-setups),
EL0. The load average was 14 for native G and above 200 for the C path, so
read the lowest of nine rounds and compare only within a table.

A parameter that its body writes through a view used to be copied by the
callee, after the caller had copied it against an alias or had built it
for this call alone. The caller now decides alone: it passes a new value
as it is and copies anything else once.

## Time

A loop of 20,000 calls, three rounds in each of three boots, the binaries
before and after turn about. `both xs xs` passes one buffer by value and as
a view, and writes both. `given (copy xs[0..n])` passes a new array, and its
time includes making it. `mark xs` passes a local that the callee writes.
`reads xs` only reads.

| Native G, lowest (median) ns per call | Before | After |
|---|---:|---:|
| 1 int, `both xs xs` | 24 (26) | 12 (14) |
| 1 int, new value | 25 (26) | 13 (13) |
| 1 int, `mark xs` | 14 (14) | 10 (10) |
| 1 int, `reads xs` | 2 (2) | 2 (2) |
| 128 ints, `both xs xs` | 56 (61) | 27 (28) |
| 128 ints, new value | 55 (57) | 27 (27) |
| 128 ints, `mark xs` | 30 (32) | 26 (26) |
| 2,048 ints, `both xs xs` | 668 (740) | 296 (431) |
| 2,048 ints, new value | 685 (724) | 322 (396) |
| 2,048 ints, `mark xs` | 406 (477) | 313 (366) |

| C path, lowest ns per call | Before | After |
|---|---:|---:|
| 1 int, `both xs xs` | 7 | 4 |
| 1 int, new value | 7 | 4 |
| 128 ints, `both xs xs` | 30 | 16 |
| 128 ints, new value | 272 | 254 |
| 2,048 ints, `both xs xs` | 524 | 291 |
| 2,048 ints, new value | 11,275 | 6,813 |

Most of the C path's time for a new array is `copy xs[0..n]` itself, which it
runs one element at a time.

## Copies, stacks and size

Sizes of cell binaries that native G builds from the same source, before and
after.

| Program | Before | After |
|---|---:|---:|
| `build_borrowed_args.g` | 108,468 | 108,196 |
| the loop above | 29,712 | 29,492 |
| `sys.home.frame.main` | 1,774,536 | 1,774,488 |
| `tests.home_services.main` | 1,773,160 | 1,773,112 |
| `sys.quic.main` | 479,828 | 479,828 |
| `tests.link.main` | 322,740 | 322,740 |

The stack for a written parameter moves from the callee to its caller, and
one is gone where both had one. `both xs xs` holds one more stack than
`xs` itself, instead of two.

A caller's copy lasts until its statement ends, where a callee's ended with
the call. `(mark x) + (mark x) + (mark x)` holds three copies at once, and a
statement with 64 such calls no longer fits a cell's data stacks.

Of the 358 programs in `src/` that a scratch tree can build, the generated
C of five changes: `sys.home.main`, `sys.home.frame.main`,
`sys.home.drawings.main` and `tests.home_services.main` lose 176 bytes
each. They share one call, of `bodies` in `sys.home.llm`, which passes
`copy` of a slice and used to copy it twice. `tests.live_tails.main` gains
15 bytes, where a copy moves from a callee to its caller.

## The other way round

Keeping the callee's copy and dropping the caller's also leaves one copy
for `both xs xs`. It changes the generated C of none of the 358 programs,
since the one shipped double copy is of a new value.

## What is left

Counted once for each program by a compiler that reports each argument of
the 358: 1,876 variable-size arguments are used where they are and 31 are
copied by their callers, at 22 places. 30 of the 31 are there because
another argument is a writable reference, a view or a block that the
compiler cannot tell apart from the value, or because the value is a
global, an element or behind a reference. The other passes a parameter on
to a function that writes it, in `tests.live_tails`.

Giving a value away at its last use would remove none of them. A value
that is dead after the call can still be written during it, and a
parameter may be its caller's to keep.
