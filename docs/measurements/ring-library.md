# 2026-12-05, std.ring, a round trip between two G cells

[Garden VM on the M5 Max](README.md#november-2026-mac-setups), EL0, the
runner's defaults. The build is `22a3397` of playbit/garden#67, which adds
the library [`std.ring`](../../src/std/ring.g) and its test and changes no
other binary. One other process held a core of the Mac for the whole
sitting, and no other Garden VM ran. Every number is one boot's own line.

A round trip of `tests.ringlib` is a `put` of a 24-byte Job by one cell, a
`take` and a `put` of a 16-byte Result by the other, and a `take` by the
first, 100,000 times. A round trip of `tests.ping` is a `send` and a
`recv` in each cell on two unbuffered channels, 1,000 times.

## A round trip

Ten boots of each, turn and turn about.

| | Median | Range |
|---|---|---|
| `tests.ringlib`, through `std.ring` | 312 ns | 306 to 329 ns |
| `tests.ping`, through channels | 84,973 ns | 83,505 to 87,413 ns |
| `tests.pingpong`, two coroutines in one cell, one boot | 18.47 ns | |

Every `ringlib` boot printed its expected lines and exited 0. The worker
cell left through the supervisor 114 to 120 times a boot: two for each of
the 50 slow round trips below, and 14 for the rest, which is what every
boot at `a028423` had without the slow ones. So the 100,000 round trips
made no sleep to speak of on that side.

## How long an end looks before it sleeps

An end with nothing to do reads the other's count `SPIN` times and then
sleeps on a channel. One look, an atomic load, a compare and a count, took
0.83 to 0.86 ns in a loop of ten million (three boots of a scratch program
at `a028423`). Five boots of `ringlib` for each value, the library rebuilt
with that `SPIN`:

| `SPIN` | Looking before a sleep | A round trip, median (range) | Worker's exits a boot |
|---|---|---|---|
| 0 | none | 86,757 ns (85,652 to 87,409) | 198,592 to 199,108 |
| 200 | 0.17 µs | 29,981 ns (25,439 to 39,822) | 56,352 to 89,746 |
| 2,000 | 1.7 µs | 709 ns (382 to 1,437) | 262 to 2,814 |
| 20,000, the library's | 17 µs | 312 ns (306 to 329), the ten boots above | 114 to 120 |
| 200,000 | 170 µs | 322 ns (313 to 323) | 112 |

- At 0 every round trip sleeps once on each side and costs what a round
  trip through channels costs: a sleep and its wake are about 43 µs.
- At 2,000 a pair of busy cells still left through the supervisor from
  some 150 to 2,700 times more in 100,000 round trips, and the boots
  differ by a factor of four.
- At 20,000 the round trips added no exits, and ten times more looking
  gained nothing. That is the library's value: an end looks for under half
  of what a sleep and its wake cost before it sleeps.

## When the other cell sleeps

`ringlib` makes 50 slow round trips in which each cell is busy for 500 µs
before it sends, so the other sleeps and a wake ends its nap. In every
boot of the sitting it counted 50 naps on its own side, and 49 or 50 on
the worker's (49 in the boots at 20,000 looks, where the count then left
out a nap that had begun before the first read; the test now counts whole
naps). No value was lost or out of order in any boot: the test checks each
one.

At `a908fbb`, the same library and the test with a sleep in `put` added,
ten boots: 306 ns a round trip (303 to 309), 50 naps on each side in every
boot, and one nap in the `put` on a full ring in every boot.

## tests/hello

Two boots at this build: 24,913 and 23,232 ns for one synchronous NOP, 28
and 27 ns for one batched. The change touches nothing `tests/hello` runs,
and its binary is the one `main` builds.

## Earlier in the same branch, and before it

- `b6ec046`, one ring one way with its own two pages and 2,000 looks: 405
  ns (345 to 437), ten boots, against 99,177 ns for `ping` in that
  sitting, with three other builds running on the Mac.
- `a028423`, a ring each way and 20,000 looks, where a store of either
  count woke a sleeper: 308 ns (301 to 315), ten boots.
- The ring under channels of playbit/garden#60, in C in the runtime, which
  this library replaces: `tests.ping` took 1.30 µs a round trip through it
  on this Mac on 2026-12-05, in another sitting.

## Not measured

The Raspberry Pi 5. A host with one CPU, such as the web host, where the
two cells never run at once and looking before a sleep only costs. More
than two cells on a machine with fewer free cores than cells. Values near
248 bytes. A quiet Mac.
