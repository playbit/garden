# 2026-12-27, one copy for an argument its callee writes, ns per call

Base `5f0aaab5d`, C path and native G, on the M5 Max host with 2,048 MiB
in the [Garden VM](README.md#november-2026-mac-setups), EL0. The Mac was
busy with other builds (load average above 200), so read the lowest of
nine rounds and not the medians.

A parameter that its body writes through a view used to be copied by the
callee, after the caller had copied it against an alias or had built it
for this call alone. The caller now decides alone: it passes a new value
as it is and copies anything else once.

## Time

A loop of 20,000 calls, three rounds in each of three boots, the four
binaries turn about. `both xs xs` passes one buffer by value and as a
view, and writes both. `given (copy xs[0..n])` passes a new array, and its
time includes making it. `mark xs` passes a local that the callee writes.
`reads xs` only reads.

| Lowest ns per call | C before | C after | Native before | Native after |
|---|---:|---:|---:|---:|
| 1 int, `both xs xs` | 7 | 4 | 17 | 8 |
| 1 int, new value | 7 | 4 | 18 | 9 |
| 1 int, `mark xs` | 3 | 3 | 10 | 7 |
| 1 int, `reads xs` | 0 | 0 | 1 | 1 |
| 128 ints, `both xs xs` | 30 | 16 | 40 | 20 |
| 128 ints, new value | 272 | 254 | 39 | 20 |
| 128 ints, `mark xs` | 15 | 15 | 21 | 19 |
| 2,048 ints, `both xs xs` | 524 | 291 | 499 | 253 |
| 2,048 ints, new value | 11,275 | 6,813 | 503 | 239 |
| 2,048 ints, `mark xs` | 336 | 292 | 276 | 212 |

The new array of 2,048 ints costs C far more than native G, before and
after. Most of it is `copy xs[0..n]` itself, which the C path runs one
element at a time.

## Copies, stacks and size

`lang/test/build_written_args.g` passes each kind of argument to a
function that writes it. Sizes are of the cell's binary.

| Program | C before | C after | Native before | Native after |
|---|---:|---:|---:|---:|
| `build_written_args.g` | 80,700 | 80,028 | 96,772 | 96,452 |
| `build_borrowed_args.g` | 88,444 | 88,156 | 107,412 | 107,140 |
| `sys.home.frame.main` | — | — | 1,761,576 | 1,761,512 |
| `tests.home_services.main` | — | — | 1,760,312 | 1,760,264 |
| `sys.quic.main` | — | — | 468,868 | 468,868 |
| `tests.link.main` | — | — | 319,204 | 319,204 |

The stack for a written parameter moves from the callee to its caller, and
one is gone where both had one. `both xs xs` holds one more stack than
`xs` itself, instead of two.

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
