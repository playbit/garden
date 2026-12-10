# 2026-12-09, a WAIT with a deadline lends its thread, a G round trip beside a sleeper

A cell whose `WAIT` has a deadline lends its thread
([the hand-off](../m3.md#the-hand-off)). The lent thread waits for the
borrowed cell's task no later than the deadline and stops it there as a
kick does (`sv/task.c` `vm_run`, `sv/cell.c` `lend_turn`). A G `send`
shares its doorbell with the `recv` after it while a coroutine waits
until a deadline, and that doorbell's `WAIT` carries the soonest one
(`lang/crtsv/send.c` `g_sv_ride`). Before, neither did, and a round trip
between two G cells took seven times as long while one of them had a
coroutine asleep ([Dec 9, a WAIT with a deadline](wait-deadline.md#g)).
[Timers](../lang.md#timers) · [Test](../../tests/handoff.c)

The [usual machine](README.md#the-usual-machine): M5 Max host, macOS
27.2, Garden VM with four vCPUs and 2,048 MiB, EL0 cells, `incognito=1`,
headless, one VM at a time, the kernel `_build/linux/Image` (sha256
bb03cd07…b879). The Mac was shared: one-minute load average 18.0 to 21.3
in the first sitting, 14.5 to 17.9 in the second. Before: PR 147's
branch at 9cc292d3, one commit short of what merged as b155c533 (that
commit changes a deadlock report's wording and docs). Ride only: the G
half of this change on it, `sv` as before. After: both halves on it, the
same diff as this change's on b155c533. Each build's `initramfs.cpio` and
test binaries kept in a directory of its own and booted from it, the
builds in turn for each program, the order rotated every round.

The program measured is `tests.ping` with a second coroutine of the
pinging cell in `sleep 10sec` through the round trips, not kept. That
`sleep` was the prelude's, which is `std.time.sleep` since PR 149:

```
  print "ping: pong has the pattern\n"
  let _ = spawn coro nap ()
  yield ()
...
fn nap = { sleep 10sec }
```

## The first sitting, six rounds

| Measure | Before | Ride only | After |
|---|---|---|---|
| `tests.ping` beside a sleeper, ns per round trip, six boots | 17,344 to 49,997, median 23,610 | 6,241 to 8,894, median 8,559 | 4,786 to 8,386, median 5,926 |
| the same, hand-offs taken of 1,000 round trips | 468 to 488 | 1,000, one refused for the deadline | 1,000 to 1,001 |
| the same, exits of the pinging cell / of the other | 4,027 / 1,054 to 1,192 | 2,027 to 2,028 / 1,013 | 2,027 to 2,028 / 1,013 |
| `tests.ping`, no sleeper, ns per round trip | 2,917 to 4,186, median 3,351 | 2,875 to 4,099, median 3,060 | 2,865 to 4,657, median 2,911 |
| `tests.pingpong`, ns per round trip | 21.34 to 28.15, median 23.6 | 20.73 to 28.51, median 25.2 | 20.88 to 34.44, median 25.7 |
| `tests/hello`, sync, ns per round trip | 1,246 to 1,566, median 1,297 | 1,179 to 1,564, median 1,265 | 1,206 to 1,920, median 1,360 |
| `tests/hello`, batched, ns per op | 5 to 8 | 5 to 8 | 5 to 8 |
| `tests/handoff`, one doorbell a side, ns, 18 passes in six boots | 2,538 to 6,605, median 2,940 | 2,614 to 3,980, median 2,941 | 2,550 to 4,140, median 2,786 |
| `tests/handoff`, two doorbells a side, ns, 18 passes in six boots | 23,595 to 103,037, median 31,393 | 23,397 to 87,863, median 32,132 | 23,202 to 110,160, median 40,580 |

## The second sitting, eight rounds

`tests/handoff` and `tests/hello` alone, before and after, the order
swapped every round.

| Measure | Before | After |
|---|---|---|
| `tests/hello`, sync, ns per round trip | 1,204 to 1,656, median 1,218 | 1,204 to 1,584, median 1,225 |
| `tests/hello`, batched, ns per op | 5 to 6 | 5 to 8 |
| `tests/handoff`, one doorbell a side, ns, 24 passes in eight boots | 2,492 to 2,985, median 2,637 | 2,493 to 11,030, median 2,609 |
| `tests/handoff`, two doorbells a side, ns, 24 passes in eight boots | 22,809 to 155,353, median 32,898 | 19,776 to 77,961, median 28,370 |

Both sittings, `tests/handoff`'s other numbers:

| Measure | Before | After |
|---|---|---|
| The lender's `COMMITTED`, ms into the borrowed cell's 100 | 19 to 48, median 23, 13 boots | 20 to 42, median 25, 13 boots |
| The lender's `WAIT` of 10 ms ended at its deadline, ms into the borrowed cell's 100 | no such case | 10 to 15, median 11, 13 boots |
| `sv`'s line | 3007 taken, 2 recalled for an event, 1 ended by the lender's stop, 2 by the borrowed cell's | 3008 taken, the same, and 1 ended at the deadline of the lender's `WAIT` |

The change rebased on `main` at b155c533, where PR 147 merged, read
5,253, 5,591 and 5,813 ns beside the sleeper, three boots after the two
sittings, and every round trip a hand-off.

## What to take from it

Beside a coroutine that waits until a deadline, a round trip between two
G cells takes 5.9 µs where it took 23.6. The pinging cell rings two
doorbells a round trip where it rang four, and every round trip is a
hand-off where fewer than half were. Without the sleeper the round trip
is 2.9 µs and the pinging cell rings one doorbell. The second, beside a
sleeper, is the clock the scheduler reads when it hands the reply out: a
`WAIT` that ends with the reply unread does not say whether the deadline
passed too. A synchronous doorbell costs 1.2 to 1.4 µs (`tests/hello`).
The rest of the 3 µs between the two is not taken apart here; the lent
thread's `ppoll` with a timeout is in it.

The ride alone takes 8.6 µs. It rings the same doorbells and every round
trip is a hand-off too, the other cell's, whose `WAIT` has no deadline.
The cell that sleeps is then the borrowed one, and each time it parks at
its deadline on the lent thread, the lend's end wakes its own thread to
sleep until that deadline (`sv/cell.c` `lend_end`). With the lend, the
cell that has the deadline is the lender, and no thread is woken.

`tests/hello`, `tests.ping` without a sleeper, `tests.pingpong` and the
hand-off's round trip in one doorbell a side are as before, within their
spread, in both sittings. With two doorbells a side, which takes no
hand-off and has no deadline, the median was higher after in the first
sitting and lower in the second, the spread 20 to 155 µs in both: the
host's wake of another vCPU, on a loaded Mac.

One boot of 14 of each build failed `tests/handoff` with "the lender's
COMMITTED came only after the borrowed cell's work", the check that a
commit's event reaches a lender within 50 ms, which
[the earlier entry](wait-deadline.md#the-ring) saw fail once in 28. It
failed before as after, and its path, the flush tick and a flush's two
syncs of the host's disk, is not this change's.

## The checks

`tests.timer`'s case of a sleeper under another coroutine's `send` and
`recv` ends in the supervisor's deadlock report when the ride's `WAIT`
carries no deadline, a one-line change to `g_sv_ride` tried for this
entry. `sv/test/ring_test.c` models a task on a lent thread that runs to
its lender's deadline, and a trace walks a lend ended there. Four
planted bugs, each a one-line change to `sv/cell.c`, all found:

| Planted bug | Found at |
|---|---|
| `cell_run` gives `vm_run` no deadline on a lent thread | the model's `vm_run`: the deadline is not the lender's |
| `lend_turn` does not end a lend at the deadline | the trace: the lend did not end there |
| `serve` refuses the hand-off for a `WAIT` with a deadline, as before | the trace: no lend taken for one |
| `cell_wake_by` is 0 for a cell that lends | the trace: the lender's deadline is not the one it rang |
