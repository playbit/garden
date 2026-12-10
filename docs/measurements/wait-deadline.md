# 2026-12-09, a WAIT with a deadline, how late a cell wakes and what the ring pays

`SYS_OP_WAIT` takes a deadline in `a`, a reading of `SYS_OP_CLOCK`, and
completes with 0 when the clock reaches it with no event unread. The
thread of a cell parked at such a `WAIT` sleeps on its wake counter with
the deadline as an absolute futex timeout. A `WAIT` without a deadline
takes the path it took, with one more word written at the park and one
more read before the thread sleeps. This entry checks that the ring's
numbers did not move and records how late a deadline wakes a cell.
[Waiting and waking](../m3.md#2-waiting-and-waking) · [Test](../../tests/waituntil.c)

The [usual machine](README.md#the-usual-machine): M5 Max host, macOS
27.2, Garden VM with four vCPUs and 2,048 MiB, EL0 cells, the kernel of
`linux/package` (sha256 b0d483fd…fbc3), `incognito=1`. The Mac was shared
and busy throughout, load average 40 to 72, so every number here is above
the README's rows for a quiet Mac. Before: `main` at 73aa6a5c. After: this
change on it. One worktree, the two builds' `initramfs.cpio` kept side by
side and booted turn and turn about with the order swapped every pair,
each running its own `/tests/*.bin`.

## The ring

| Measure | Before | After |
|---|---|---|
| `tests/hello`, sync, ns per round trip, six boots | 1,285 to 3,146, median 1,595 | 1,408 to 1,862, median 1,595 |
| `tests/hello`, batched, ns per op, six boots | 6 to 7 | 7 to 10 |
| `tests/handoff`, a round trip with both in one doorbell a side, ns, 12 passes in four boots | 2,855 to 3,816, median 3,294 | 2,612 to 3,666, median 3,135 |
| `tests/handoff`, a round trip with two doorbells a side, ns, 12 passes in four boots | 40,671 to 53,102, median 43,515 | 38,580 to 49,449, median 42,308 |
| `tests/handoff`, the lender's `COMMITTED`, ms into the borrowed cell's 100, 20 boots | 18 to 30, median 20 | 19 to 34, median 20.5 |
| `tests/handoff`, `sv`'s line | 3007 taken, 2 recalled for an event, 1 ended by the lender's stop, 2 by the borrowed cell's | the same |

Neither build is faster. Paired by boot, hello's sync number is lower
after in three pairs of six and higher in three, and the spread within a
build is wider than any difference between them. The hand-off's round
trip, a `WAIT` without a deadline on both sides, has the same median to
within its spread. An earlier sitting of six and four boots a build, with
the deadline looked for on every step of a thread where it is now looked
for only while the cell waits, read hello 1,541 and 1,578 ns and the
hand-off's round trip 2,861 and 2,868 ns.

One boot of 28 after failed `tests/handoff`: "the lender's COMMITTED came
only after the borrowed cell's work", the check that the event of a commit
without SYNC reaches a lender within 50 ms. None of 28 before did. The
check times the flush tick and a flush's two syncs of the host's disk,
with the load at 53 to 59 in that boot's minute. The change is not on that
path: the lender's `WAIT` has no deadline, and its thread is recalled by
the kick as before. That boot's output beyond the line was not kept, so
its mechanism is not established here.

## How late a deadline wakes a cell

`tests/waituntil`, six boots. Late is the cell's reading of `CLOCK` after
the `WAIT` returned, less the deadline: the futex timeout, the thread's
turn under the lock and the answer to the cell's call.

| Measure | Six boots |
|---|---|
| A sleep of 20 ms, the only cell of the run | 802 to 2,091 µs late, median 934 |
| 100 sleeps of 1 ms, mean | 300 to 1,032 µs late, median 650 |
| 100 sleeps of 1 ms, worst | 417 µs to 26.2 ms late, median 5.3 ms |
| A cell paused over its deadline, from the resume to awake | 148 to 1,339 µs, median 224 |

What to take from it. A deadline is met to within a millisecond on
average and several at worst, in a VM on a loaded Mac. That is the
host's wake of an idle vCPU, which the display's tick measured before:
`sv`'s timerfd read 121 to 9,314 µs late on an idle guest, mean 591
([M4 step 8](m4-step-8-numbers.md)). A cell that sleeps leaves its vCPU
idle, so every deadline pays that wake once for the thread and, where
the cell's task last ran on another vCPU, once more. A timer in a cell
is good for timeouts, retries and blinking cursors. Motion on the
display stays on the display's tick. The Raspberry Pi 5 is unmeasured.

## G

A `select`'s `until` case keeps its deadline on the coroutine, and the
scheduler's `WAIT` carries the soonest
([Timers](../lang.md#timers)). Before: the commit of the supervisor's
half, f96b19bd. After: the `until` case, `sleep` and `std.timer` on it.
Same sitting and method, six boots a build of each program, load average
66 to 150.

| Measure | Before | After |
|---|---|---|
| `tests.pingpong`, two coroutines, ns per round trip | 22.71 to 24.85, median 23.9 | 22.77 to 28.04, median 24.0 |
| `tests.ping`, two cells, a `send` and the `recv` after it, ns per round trip | 2,906 to 4,322, median 3,436 | 3,255 to 3,874, median 3,410 |
| `tests.hello`, sync, ns per round trip | 1,281 to 1,432, median 1,304 | 1,274 to 1,503, median 1,316 |

A program with no deadline pays nothing that shows: the scheduler tests
one count where it tested another.

One that has a deadline pays for it between cells. `tests.ping` with a
second coroutine of the pinging cell asleep in `sleep 10sec`, a copy made
for the measurement and not kept: 23,720 to 24,426 ns per round trip in
six boots, median 24,000, seven times the 3,410. Two things are given up
while a coroutine waits until a deadline. The `send` does not share its
doorbell with the `recv` after it, since that doorbell's `WAIT` has no
deadline. The supervisor does not lend the thread of a cell whose `WAIT`
has one. A round trip is then two doorbells and two wakes a side, with one
reading of the clock after each `WAIT`. A `yield ()` reads the clock too
while a coroutine waits until a deadline: 100,000 yields of a lone
coroutine took 4 to 5 ns each, and 1,331 to 1,338 ns each beside a
coroutine in `sleep 5sec`, in three boots of a program not kept. A
deadline of `std.timer.NEVER` is kept nowhere and costs none of this.

`tests.timer` checks the rest: a set's heap in order, a stopped and a
missed timer, a loop on a channel and a set at once, a deadline on
another cell's answer, and a sleeper woken while another coroutine's
`send` and `recv` wait on a cell, and a cell that sleeps while a message
it has no room for heads its queue. The sleeper under a `send` ends in
the supervisor's deadlock report when the `send` rides a `WAIT` without
the deadline, as it did before the scheduler's count of sleepers kept it
from riding. The cell on a full queue ended with "a message heads the
queue for a channel that has no room for it and nothing receives on it"
before the scheduler let a sleeper wake to receive it. Until it does,
the cell's `WAIT`s return at once, the message being unread: it spins.

## The host test

`sv/test/ring_test.c` draws a deadline for half of its `WAIT`s and for a
quarter of the doorbells that end in one, models each thread's sleep by
the deadline it read as it went to sleep, and lets time pass when every
thread sleeps. Two traces walk the cases by hand. Five planted bugs, each
a one-line change to `sv/cell.c`, all found:

| Planted bug | Found at |
|---|---|
| The end of a lend does not wake the thread of a cell that parked at a deadline on the borrowed thread | the trace: its wake counter did not move |
| A `WAIT` with a deadline lends its thread | the trace: the lender is lent |
| A resume does not wake the thread of a cell paused at a deadline | seed 2: a thread asleep past no deadline whose cell has one |
| The deadline never makes the cell runnable | the trace: 32 sleeps and still waiting |
| A `WAIT` ignores a deadline already reached | the trace: the cell parked |
