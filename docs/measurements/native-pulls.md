# 2026-12-25, a native coroutine switch looks no further than the channels a program has used

Mac mini with an Apple M4 Pro, 14 logical CPUs, macOS 27.0.1 and 16 KiB
Mac pages. Otherwise the [usual Garden VM](README.md#november-2026-mac-setups),
EL0 without nesting, one VM at a time. Other work kept the Mac at a load
of 13 to 20.

At each switch the native runtime looks for pulls that no task waits for
any more. It went through all 80 channel records, and now stops at the
highest one a program has used. A new channel takes the lowest free one.

Both programs were built by the native compiler, from a tree with the
change to `lang/native/coro.c` and one without. They ran on one image,
in alternating order. No samples were discarded.

| | Pairs | Before, median (range) | After, median (range) |
|---|---:|---:|---:|
| `tests.ping_pong`, one cell | 16 | 92.5 ns (91.9 to 93.8) | 53.8 ns (53.1 to 55.3) |
| `tests.ping`, two cells | 12 | 16.3 µs (13.9 to 17.9) | 16.0 µs (13.2 to 19.6) |

The first is 42% less. The second shows no difference at this spread.
These programs hold a few channels. One that has held them all gains
nothing.

In a trial with 96 records `tests.ping_pong` took 98.2 ns (97.0 to 99.3)
before the change and 53.0 ns (52.3 to 54.3) after it. Each is 16 runs,
in alternation with 16 of the 80-record tree without the change.

`tests/hello` is C and links none of this runtime. As a control, four
alternating pairs at a load of 3 took 1,079 ns (1,034 to 1,109) without
the change and 1,073 ns (1,027 to 1,104) with it, and 5 ns batched in all.
