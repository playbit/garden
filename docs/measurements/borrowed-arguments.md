# 2026-12-26, variable-size arguments read in place, data stacks, copies and call time

A call used to copy every by-value argument of variable size onto a data
stack of the callee. Now it is copied only where the call could change it
([data stacks](../lang.md#data-stacks)). Before is `b72dcd545`. After is that
commit with this change. Counts are the [stack report](../lang.md#the-stack-report)'s,
of one source tree through both host compilers.

## One pathless wait

`std.fs.wait` in [fs_wait_bench](../../src/tests/fs_wait_bench.g), before and
after:

| Data stack | Before | After | Why |
|---|---:|---:|---|
| `wait`, the constructed `Request` | 1 | 1 | It needs a place |
| `call`, parameter `q` | 1 | 0 | Its caller's value cannot change |
| `exchange`, parameter `q` | 1 | 0 | The same |
| `exchange`, the constructed `PATH_PREFIX` request | 1 | 1 | Needed for a long path only |
| `exchange`, the first `send`'s message | 1 | 1 | Packs the path behind the fixed part |
| `exchange`, the second `send`'s message | 1 | 1 | The same, and it lives while the send waits |
| Total | 6 | 4 | |

A `Request` is 424 bytes before its path and a `Reply` is 776, which takes no
data stack. The message sent is the same. For a wait the client wrote the
request four times (construct, `call`, `exchange`, pack) and now writes it
twice, 1,696 and 848 bytes. The receiver, `sys.fs.serve`, takes each message
into one stack, before and after. A coroutine frame is as large as before: it
held a pointer to the parameter's stack and now holds one to the caller's value.

`python3 -B tests/fs-wait.py --measure`, three runs of each build turn about
on a loaded Mac, showed no difference in close or wake times. The disk
dominates them at 15 to 40 ms a close.

## All programs

Static slots plus the need of every coroutine root, over the 327 programs
under `src/`. 118 changed, three of them up. In the two link tests `sys.link`
passes a `let` beside a block, which its caller now copies.

| Program | Before, static and coroutines | After |
|---|---:|---:|
| All 327 | 2,549 and 767 | 2,357 and 690 |
| `tests.fs_wait.main` | 8 and 36 | 6 and 24 |
| `tests.home_clock.main` | 6 and 18 | 4 and 12 |
| `sys.home.drawings.main` | 20 and 49 | 20 and 41 |
| `sys.home.main` | 20 and 33 | 20 and 29 |
| `sys.home.document.main` | 6 and 6 | 4 and 4 |
| `sys.compositor.main` | 17 and 3 | 14 and 3 |
| `sys.quic.main` | 11 and 1 | 12 and 1 |
| `tests.direct_link.main` | 5 and 17 | 4 and 19 |
| `tests.link.main` | 11 and 27 | 10 and 30 |

`sys.fs.main` and `sys.fs.peer.main` keep 62 and 64. With Home's Clock watcher as a coroutine
([the earlier count](data-stack-demand.md#home-and-a-pathless-wait)), the
drawings worker, both document roots, the desktop and its owner take 51
slots with the static ones, from 61.

The C emitted for `tests.home_clock.main` calls a copy helper of a type in 2
places, from 353.

## Two further steps, counted only

Each was tried alone in the C compiler's placement, on top of this change.
No code was emitted for either. Their counts lack the copies a function makes
of parameters it writes through a view, which add 1 static and 5 to coroutines.

| Step | Static | Coroutines | `std.fs.wait` |
|---|---:|---:|---:|
| Arguments read in place | 2,357 | 690 | 4 |
| Also construct a record sent whole directly in its message | 2,293 | 655 | 3 |
| Or give a temporary's stack back once its call is done | 2,299 | 655 | 3 |

The two reach the same temporaries. The first also saves writing the fixed
part once, but needs a second way to construct in every compiler. The second
only changes when a number is free, which is what
[stacks that belong to live values](../lang_plan.md#data-stacks-for-live-values)
decide at run time. Neither is taken here.

## A record through three calls

A record passed by value through functions that only read it, 200,000 times
a size, five rounds in each of three boots. The four binaries took turns in
the [M5 Max Garden VM](README.md#november-2026-mac-setups), macOS 27.2, EL0
cells, under load from other builds. Medians of 15 in ns a chain, with the
fastest in parentheses, which the load disturbs least.

| Value | C before | C after | Native G before | Native G after |
|---|---:|---:|---:|---:|
| `rec` with `arr 512 byte` and empty text | 25.1 (22.2) | 1.2 (1.0) | 69.8 (59.5) | 3.8 (3.6) |
| The same with 256 bytes of text | 39.6 (35.3) | 1.1 (1.1) | 136.9 (78.8) | 4.2 (3.6) |
| The same with 4,096 | 233 (169) | 1.1 (1.1) | 257 (207) | 4.0 (3.7) |
| `rec` of an `int` and 4,096 bytes of text | 196 (150) | 1.1 (1.1) | 346 (189) | 3.9 (3.3) |
| `buffer int` of 512, two calls | 180 (122) | 0.6 (0.6) | 209 (121) | 2.5 (2.2) |

The time no longer depends on the size. In the C column LLVM can then
inline the whole chain, so 1 ns is not the cost of three calls.
