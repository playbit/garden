# 2026-11-14, a spawn in the language waits for the cell's start: what a spawn takes

A `spawn` in the language is now a suspension point (docs/lang.md 4,
"Actors"; [PR 181](https://playbit.garden/historical/pr181.md), step 3): the coroutine that spawns parks on
the Cell capability until the cell rings `CELL_READY` at the end of its
start, its globals' initializers and the check of its first message
among it, or until its `ENDED`. Before, a spawn returned once `CELL_FORK`
had. What that wait costs a spawn, and a program of three.

[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), one sitting,
load average 4.1–4.5. They ran two builds of each program turn and turn
about under one `sv` and one runtime: the program compiled by step 1's
compiler ([PR 181](https://playbit.garden/historical/pr181.md) at 369a06e, whose C rings `CELL_READY` from
`_start`, before the roots and the initializers, and whose spawn does not
wait), and by this one (at 8038f29). Each on a clone of the store image.

## A spawn

A program not committed, 20 spawns in a loop of a function that sends
one value and returns, each spawn timed by `ticks` from before it to
after it, then the value received and the `cell` handle dropped, so
that in both builds every child has run before its drop:

```
fn main = {
  let freq = hz ();
  let done, got = channel int 1;
  var rest = 0;
  var worst = 0;
  var first = 0;
  for i in 0..20 {
    let t0 = ticks ();
    let c = spawn idle (clone done);
    let t = ns (ticks () - t0) freq;
    if i == 0 then first = t else { rest = rest + t; if t > worst then worst = t; };
    assert try recv got == 1;
    drop c;
  };
  print "spawnbench: the first spawn " (first / 1000) " us, the next 19 " (rest / 19000) " us on average, the longest " (worst / 1000) " us\n";
};
fn idle done wchan int = { try send done 1; };
fn ns ticks int, freq int -> int = ticks / freq * 1000000000 + ticks % freq * 1000000000 / freq;
```

Five boots of each.

| | step 1 | this change |
|---|---|---|
| the first spawn, into a slot never used, us | 2,130 / 2,053 / 1,945 / 2,020 / 2,048 | 3,391 / 3,503 / 3,434 / 3,874 / 3,566 |
| the next 19, on average, us | 1,717 / 1,673 / 1,810 / 1,932 / 1,958 | 2,686 / 2,801 / 2,632 / 2,625 / 2,624 |
| the longest of the 19, us | 18,644 / 18,448 / 21,299 / 21,849 / 23,677 | 22,140 / 25,519 / 21,146 / 19,941 / 22,044 |
| children the drop stopped after they had sent, of 20 | 4 / 2 / 5 / 5 / 2 | 12 / 13 / 14 / 11 / 14 |

The wait is the child's start: its first entry, `cell_init` with its
heap's first access, the initializers, and the doorbell of its
`CELL_READY`, then the parent's `WAIT` and the scheduler's dispatch. It
adds about 1.5 ms to the first spawn, at the medians 2,048 against
3,503 us, and about 0.8 ms to a later one, 1,810 against 2,632. In
step 1's build the parent also waited for the child, at the receive,
which is not timed; the drop then found more of this change's children
not yet ended, since its receive came sooner after the send. The
longest spawn, about 20 ms, is the same in both builds, so it is not the
wait: it is not explained here.

## Three spawns in a program

`tests.actors` spawns three cells one after the other, then trades
three jobs with them. `sv`'s line for its main cell at the end, five
boots of each:

| | step 1 | this change |
|---|---|---|
| main's cell, wall ms | 11 / 11 / 12 / 12 / 12 | 14 / 15 / 14 / 15 / 14 |
| its exits | 34 / 34 / 34 / 34 / 34 | 38 / 36 / 37 / 36 / 36 |

About 1 ms a spawn, and an exit or two more for the three, the `WAIT`s
that wait for the starts. The program prints the same lines.

## Not moved, and not measured

- `tests.ping`'s 1,000 round trips, which come after its one spawn,
  three boots of each: 112,494 / 111,450 / 111,136 ns a round trip with
  step 1's build and 110,136 / 112,914 / 111,719 with this one.
- `tests/hello` was not measured against a before here. The change on a
  C program's path is three instructions once in `_start`, a load of
  `cell_starts_itself` and a branch, which its timed loop does not run;
  one boot of this change counted 1,001,037 exits, the count of
  docs/measurements/cell-started.md.
- A spawn whose `READY` is read from behind a message the spawner has
  no room for yet (lang/crtsv.c `g_sv_behind`) waits in a loop of
  `WAIT`s that return at once: a cell given sixteen values of 1,000
  bytes that spawns before it reads them, as `tests.startfail`'s reader
  does, made 53 exits in one boot, where the same cell without its spawn
  made 10 on the build before the loop. Its time is not measured.
