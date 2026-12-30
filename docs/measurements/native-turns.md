# 2026-12-29, turns in a busy native cell, cost of a message and lateness of a timer

The [usual M5 Max and Garden VM](README.md#november-2026-mac-setups), EL0
without nesting, `incognito=1`, one VM at a time. Other work kept the Mac at a
load of 4 to 8.

The native scheduler changed in three ways, all in `lang/native/coro.c`:

- A task that is ready runs before the scheduler collects more events.
- While a task sleeps until a deadline, a busy cell reads the clock now and
  then. A reading is an exit of over a microsecond.
- A `recv` or a `select` that finds a message from another cell lets the
  ready tasks run before it returns with it. A `select` with a `default`
  does not.

In the tables "before" is main at 3763ea731, compiler and runtime, and "now"
is the same main with this change.

## Who gets a turn

One task reads a channel whose peer always has a word ready, and works 30 µs
on each. Beside it a task yields, sleeps five times for 1 ms and exchanges
words with a third task. The table says when that task was done. One run each,
stopped after a second.

| The reader | C | Before | Now |
|---|---:|---:|---:|
| `recv` | 5 ms | not in 1 s | 10 ms |
| `select` with that arm only | 6 ms | not in 1 s | 10 ms |
| `select`, a quiet arm first | 5 ms | not in 1 s | 10 ms |
| `select`, a quiet arm last | not in 1 s | not in 1 s | 10 ms |
| `select`, `until` last | not in 1 s | not in 1 s | 10 ms |
| `select` with a `default` | not in 1 s | not in 1 s | not in 1 s |
| A `send` whose peer keeps up | not in 1 s | not in 1 s | not in 1 s |

Through C a `recv` always waits, so the ready tasks run once for each
message. A `select` there tries every arm but the last without waiting, so a
busy arm that is not last keeps the others out.

## How often to read the clock

Worst lateness of a 1 ms timer in three runs, and the median cost of a
private round trip beside a task that sleeps for ten minutes. "Work" is what
each task does in a turn. The builds differ in that number only. The round trip
is the median of 24 samples in 8 rounds.

| A reading every | Private exchange, no work | The same, 50 µs of work | Reader of a stream, 50 µs of work | Private round trip |
|---|---:|---:|---:|---:|
| 16 turns | 64 µs | 385 µs | 696 µs | 220 ns |
| 64 turns | 207 µs | 839 µs | 2.4 ms | 97 ns |
| 256 turns | 896 µs | 6.4 ms | 12.7 ms | 66 ns |
| never | | | | 55 ns |

64 is the choice: it takes back three quarters of the cost, and a timer was at
most 2.4 ms late with 50 µs of work a turn, where 256 lets it slip most of a
frame at 60 Hz. That is no bound: the same program was 2.7 ms late earlier that
day and 4.3 ms in review. Before, the timer in the private exchange never fired
in 3 s, with or without work, nor did the one beside the reader with 50 µs of
work.

A trial that went by the counter register, one reading in 50 µs, was not
taken: the number of readings would follow real time, and a
[simulated run](../sim.md) could not repeat itself.

## What it costs

Medians in ns, with quartiles, of 24 rounds. The builds took turns on one
image. No samples were discarded. The streams with a buffer of 0 to 2 have 96
samples, the other rows 72.

Nothing else in the cell:

| | C | Before | Now |
|---|---:|---:|---:|
| Round trip between two cells | 2628 (2615 to 2666) | 2710 (2692 to 2805) | 2718 (2698 to 2805) |
| Stream between cells, unbuffered | 9451 (9360 to 10103) | 9807 (9460 to 10312) | 9731 (9471 to 10385) |
| Stream, buffer of 1 | 6280 (6148 to 6644) | 4357 (3633 to 5094) | 4619 (3764 to 5023) |
| Stream, buffer of 2 | 3141 (3012 to 3350) | 2803 (2677 to 3020) | 2834 (2735 to 3051) |
| Stream, buffer of 16 | 2492 (2443 to 2552) | 2595 (2547 to 2764) | 2650 (2576 to 2762) |
| The same through a `select` | 2513 (2479 to 2578) | 2666 (2623 to 2771) | 2696 (2637 to 2776) |
| Stream of two-field records, buffer of 16 | 2537 (2500 to 2576) | 3104 (3061 to 3175) | 3103 (3054 to 3227) |
| The same through a `select` | 2474 (2440 to 2560) | 3240 (3169 to 3290) | 3301 (3193 to 3366) |
| Private round trip, unbuffered | 23 (22 to 23) | 46 (45 to 48) | 47 (46 to 49) |
| Private round trip, buffer of 1 | 23 (22 to 23) | 46 (46 to 48) | 47 (46 to 49) |
| `yield ()` | 5 (5 to 6) | 9 (9 to 9) | 8 (8 to 9) |

Beside a task that sleeps for ten minutes:

| | C | Before | Now |
|---|---:|---:|---:|
| Round trip between two cells | 3086 (3072 to 3110) | 3336 (3306 to 3539) | 3370 (3339 to 3579) |
| Stream between cells, unbuffered | 10371 (10221 to 11194) | 9556 (9472 to 10480) | 9885 (9524 to 10517) |
| Stream, buffer of 1 | 5486 (5198 to 5818) | 4769 (3989 to 5443) | 4960 (4393 to 5295) |
| Stream, buffer of 2 | 4409 (4274 to 4559) | 3192 (3074 to 3402) | 3263 (3163 to 3514) |
| Stream, buffer of 16 | 4108 (4049 to 4216) | 2922 (2865 to 3031) | 3008 (2911 to 3104) |
| The same through a `select` | 4165 (4090 to 4255) | 3048 (2991 to 3165) | 3128 (3051 to 3202) |
| Stream of two-field records, buffer of 16 | 4141 (4061 to 4264) | 3326 (3241 to 3453) | 3193 (3114 to 3299) |
| The same through a `select` | 2490 (2441 to 2577) | 2992 (2913 to 3126) | 3328 (3217 to 3443) |
| Private round trip, unbuffered | 22 (22 to 23) | 52 (51 to 54) | 96 (94 to 99) |
| Private round trip, buffer of 1 | 23 (22 to 24) | 53 (52 to 55) | 96 (95 to 99) |
| `yield ()` | 1229 (1225 to 1248) | 1317 (1305 to 1336) | 1315 (1302 to 1328) |

Two paths cost more, with quartiles apart from those before, both beside a
sleeping task:

- A private round trip takes 96 ns where it took 52, for the clock.
- A `select` on a stream of two-field records took 3,328 ns where it took
  2,992, 11% more. The series for the clock had 11% too, and 12% with a build
  that never reads it, so the clock is not the cause. Without a sleeping task
  the difference is 2%. The cause is not known.

The other rows differ by up to 6%, with quartiles that overlap. The largest
is the stream with a buffer of 1, which was 5% faster than before in the series
for the clock. Reader and writer fall in and out of step in such a stream.

`tests.ping_pong` and `tests.ping` themselves, in 24 rounds of their own:

| | C | Before | Now |
|---|---:|---:|---:|
| `tests.ping_pong`, private round trip | 21.1 (20.1 to 21.6) | 47.2 (46.7 to 47.7) | 46.9 (46.6 to 47.2) |
| `tests.ping`, round trip between two cells | 2681 (2670 to 2687) | 2768 (2752 to 2785) | 2778 (2760 to 2790) |

`tests/hello` is C and links none of this. Its binary and Bedrock's are the
same bytes in both trees. Twenty pairs took 1,102 ns (1,098 to 1,112) before
and 1,099 ns (1,097 to 1,103) after, and 5 ns batched.
