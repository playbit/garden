# 2026-12-28, turns in a busy native cell, cost of a message and lateness of a timer

Mac mini with an Apple M4 Pro, 14 logical CPUs, macOS 27.0.1 and 16 KiB
Mac pages. Otherwise the [usual Garden VM](README.md#november-2026-mac-setups),
EL0 without nesting, `incognito=1`, one VM at a time. Other work kept the
Mac at a load of 5 to 8.

The native scheduler changed in three ways, all in `lang/native/coro.c`:

- A task that is ready runs before the scheduler collects more events.
- While a task sleeps until a deadline, a busy cell reads the clock now and
  then. A reading is an exit of over a microsecond.
- A `recv` or a `select` that finds a message from another cell lets the
  ready tasks run before it returns with it. A `select` with a `default`
  does not.

In the tables "before" has none of the three. "Every 16" has the first two,
with a reading in 16 turns.

## Who gets a turn

One task reads a channel whose peer always has a word ready, and works 30 µs
on each. Beside it a task yields, sleeps five times for 1 ms and exchanges
words with a third task. The table says when that task was done. One run each,
stopped after a second.

| The reader | C | Before | Now |
|---|---:|---:|---:|
| `recv` | 6 ms | not in 1 s | 10 ms |
| `select` with that arm only | 6 ms | not in 1 s | 11 ms |
| `select`, a quiet arm first | 5 ms | not in 1 s | 10 ms |
| `select`, a quiet arm last | not in 1 s | not in 1 s | 10 ms |
| `select`, `until` last | not in 1 s | not in 1 s | 11 ms |
| `select` with a `default` | not in 1 s | not in 1 s | not in 1 s |
| A `send` whose peer keeps up | not in 1 s | not in 1 s | not in 1 s |

Through C a `recv` always waits, so the ready tasks run once for each
message. A `select` there tries every arm but the last without waiting, so a
busy arm that is not last keeps the others out.

## How often to read the clock

Worst lateness of a 1 ms timer in three runs, and the median cost of a
private round trip beside a task that sleeps for ten minutes. "Work" is what
each task does in a turn.

| A reading every | Private exchange, no work | The same, 50 µs of work | Reader of a stream, 50 µs of work | Private round trip |
|---|---:|---:|---:|---:|
| 16 turns | 70 µs | 401 µs | 811 µs | 238 ns |
| 64 turns | 264 µs | 897 µs | 2.6 ms | 107 ns |
| 256 turns | 1.0 ms | 6.5 ms | 13.5 ms | 74 ns |
| never | | | | 61 ns |

64 is the choice: it takes back three quarters of the cost, and a timer was at
most 2.6 ms late with 50 µs of work a turn, where 256 lets it slip most of a
frame at 60 Hz. That is no bound: a run of the same program in review saw 4.3
ms. A trial that went by the counter register, one reading in 50 µs, gave 64
ns and 64 µs. It was not taken: the number of readings would follow real time,
and a [simulated run](../sim.md) could not repeat itself.

## What it costs

Medians in ns, with quartiles, of 48 samples in 12 rounds. The builds took
turns on one image. No samples were discarded. The streams with a buffer of
0 to 2 come from a second series of 12 rounds.

Nothing else in the cell:

| | C | Before | Every 16 | Now |
|---|---:|---:|---:|---:|
| Round trip between two cells | 3029 (2997 to 3068) | 2988 (2961 to 3026) | 3001 (2990 to 3035) | 2989 (2955 to 3030) |
| Stream between cells, unbuffered | 12231 (11781 to 12389) | 11614 (11209 to 11909) | 11611 (11025 to 11801) | 11582 (11385 to 11840) |
| Stream, buffer of 1 | 6724 (6372 to 7408) | 3953 (3512 to 4316) | 3830 (3421 to 4289) | 3863 (3461 to 4278) |
| Stream, buffer of 2 | 3812 (3468 to 4074) | 2251 (2113 to 2413) | 2315 (2069 to 2530) | 2267 (2150 to 2436) |
| Stream, buffer of 16 | 2017 (1885 to 2127) | 1768 (1710 to 1829) | 1796 (1741 to 1883) | 1805 (1758 to 1904) |
| The same through a `select` | 2211 (2104 to 2460) | 1933 (1856 to 2032) | 1939 (1854 to 2041) | 1915 (1866 to 2167) |
| Private round trip, unbuffered | 28 (28 to 29) | 54 (54 to 55) | 53 (52 to 54) | 55 (53 to 56) |
| Private round trip, buffer of 1 | 27 (27 to 29) | 54 (53 to 54) | 53 (52 to 54) | 53 (52 to 54) |
| `yield ()` | 7 (7 to 8) | 12 (11 to 12) | 10 (10 to 11) | 10 (10 to 11) |

Beside a task that sleeps for ten minutes:

| | C | Before | Every 16 | Now |
|---|---:|---:|---:|---:|
| Round trip between two cells | 3488 (3432 to 3508) | 3622 (3576 to 3840) | 3622 (3585 to 3665) | 3625 (3604 to 3700) |
| Stream between cells, unbuffered | 13333 (13157 to 13449) | 12296 (11580 to 12402) | 12366 (12112 to 12454) | 12271 (12173 to 12462) |
| Stream, buffer of 1 | 6617 (6314 to 7199) | 3941 (3534 to 4373) | 4160 (3959 to 4558) | 4257 (3943 to 4633) |
| Stream, buffer of 2 | 4074 (3967 to 4152) | 2444 (2275 to 2624) | 2481 (2356 to 2749) | 2539 (2416 to 2786) |
| Stream, buffer of 16 | 3748 (3702 to 3932) | 1823 (1756 to 1884) | 1840 (1793 to 1942) | 1914 (1822 to 2105) |
| The same through a `select` | 3811 (3738 to 4257) | 1984 (1932 to 2053) | 2006 (1945 to 2180) | 2159 (1978 to 2359) |
| Private round trip, unbuffered | 28 (27 to 29) | 61 (60 to 62) | 237 (235 to 239) | 107 (105 to 110) |
| Private round trip, buffer of 1 | 27 (26 to 28) | 61 (60 to 62) | 235 (234 to 237) | 104 (103 to 105) |
| `yield ()` | 1310 (1304 to 1325) | 1401 (1391 to 1407) | 1396 (1389 to 1406) | 1398 (1394 to 1403) |

Beside a sleeping task three paths can cost more than a few percent:

- A private round trip takes 107 ns where it took 61.
- A stream with a buffer of 1 took 8% more than before in this series. The
  first series had it too, right after a run of round trips, and there it
  took 5,934 ns (4,741 to 7,295) against 4,484 (3,750 to 5,544), 32% more.
  With 2 µs of work a message the difference is 1%. Reader and writer fall in
  and out of step in such a stream, and an exit for the clock disturbs that.
- A `select` on a stream with a buffer of 16 took 9% more, with quartiles
  that overlap.

All of them stay below the build through C, except the private round trip.

`tests/hello` is C and links none of this. Its binary and Bedrock's are the
same bytes with either runtime. Six runs with each image took 1,176 ns (1,165
to 1,244) before and 1,178 ns (1,154 to 1,183) after, and 5 to 6 ns batched.
