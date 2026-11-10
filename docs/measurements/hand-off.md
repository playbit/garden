# 2026-11-10, the hand-off: a waiting cell's thread runs the cell it woke

docs/m3.md 2, "The hand-off": when a doorbell ends with its cell parked in
`WAIT` and made exactly one other cell runnable, the thread that served
it runs that cell's vCPU in place of waking its thread. No change in
`cell/sys.h` or the cell runtime. Mac17,7, Apple M5 Max, macOS 27.2
(26B123); the Garden image, Linux 7.3.3, 4 KiB host pages, 4 CPUs and
2,048 MiB, nested under Virtualization.framework; every boot with
`incognito=1`. Before: `main` at 512580a, the send and its `WAIT` in one
doorbell merged. After: this change on it. One checkout and one set of
app images, booted turn and turn about on the initramfs of either `sv`,
so the two columns of a row differ by `sv` alone. Three boots a side;
`apps/handoff` makes three passes of 1,000 in a boot, so its rows are the
median of nine with the lowest and highest. The load average was 4 to 5.

| Measure | Before | After |
|---|---|---|
| `apps/hello`, sync, ns per round trip | 32,246 / 30,749 / 31,214 | 31,689 / 30,746 / 31,283 |
| `apps/hello`, batched, ns per op | 35 / 33 / 33 | 36 / 33 / 33 |
| `apps/hello`, exits | 1,001,035 | 1,001,035 |
| `apps/ping` with `apps/pong`, standing, ns per round trip | 102,618 / 101,811 / 102,707 | 115,201 / 101,539 / 101,537 |
| the same, batched: the send and the `WAIT` in one doorbell in both cells | 92,627 / 94,106 / 93,522 | 63,216 / 62,674 / 62,082 |
| the same, counted | 101,785 / 101,353 / 102,486 | 103,771 / 101,352 / 100,926 |
| ping and pong, 30 more boots a side: standing, median (lowest to highest) | 100,752 (99,737 to 126,717) | 100,889 (99,561 to 115,666) |
| the same, batched | 93,102 (66,476 to 94,377) | 61,397 (60,785 to 68,547) |
| the same, counted | 100,497 (99,391 to 127,187) | 100,766 (99,953 to 111,561) |
| ping and pong, exits, over those 30 | 5,032 to 5,038 and 5,008 to 5,011 | 5,032 to 5,038 and 5,010 to 5,011 |
| ping and pong, `sv`'s line | none | 1002 taken on all 33 boots: the greeting, the pair behind a refused send and the 1,000 round trips of the batched pass; nothing recalled, ended by a stop or refused |
| `apps/handoff`, an exit (a NOP), ns | 30,928 (30,438 to 32,890) | 31,558 (30,911 to 33,252) |
| `apps/handoff`, a round trip, a `MSG_SEND` and a `WAIT` in two doorbells a side, ns | 101,921 (100,358 to 107,027) | 103,484 (102,077 to 116,910) |
| `apps/handoff`, a round trip, both in one doorbell a side, ns | 93,211 (92,713 to 95,166) | 63,211 (61,676 to 67,002) |
| `apps/handoff`, a third cell's message to a lender and the lender's answer back, while the borrowed cell computes, µs | 113 / 120 / 115: the lender's thread is asleep and is woken | 131 / 127 / 133: the lender's thread is in the borrowed vCPU and is kicked out of it |
| `apps/handoff`, the lender's `COMMITTED` after a commit without `SYNC`, into the borrowed cell's 100 ms of computing, ms | 21 / 20 / 21 | 21 / 20 / 20 |
| `apps/handoff`, `sv`'s line | none | 3006 taken, 2 recalled for an event, 1 ended by the lender's stop, 1 by the borrowed cell's, on each of these boots and on 40 in a row before the rebase |
| `apps/handoff` with `compositor=0`, `sv`'s line | none | 1 taken, 1 ended by the Display's holder, 200 refused for the holder, on 21 boots in a row before the rebase and one after |

What to take from it. A round trip with the send and the `WAIT` in one
doorbell a side is two exits and nothing else: 61.4 µs over 30 boots of
ping and pong where it was 93.1, and 63.2 in `apps/handoff` beside an
exit of 31.6 where it was 93.2 beside 30.9. The two wakes of a thread
asleep on another CPU are gone, 16 µs each on these boots (the spike of
the same morning saw 19.7, on boots whose batched round trip was 98 µs).
The round trip in two doorbells a side is what it was, 100.8 against
100.9 over the 30 boots: a doorbell that does not end in a `WAIT` slot is
served as before, wake for wake, and a doorbell that is only a `WAIT`
wakes nobody. `apps/hello`'s exit and its batched op are what they were:
what a doorbell costs more is a look at its last slot. The first boot of
the three in the after column fell on a slow stretch of the machine,
which its exits show, 31.5 to 33.3 µs, and with them its two-doorbell
rows, 109 to 117 in `apps/handoff` and 115 in ping; the 30 boots are the
better measure of that path. One boot of the 30 on `main`'s `sv` made the
batched pass in 66.5 µs: the kernel had both cells' threads on one CPU,
where a wake is a switch, which the spike measured by pinning them, 63.1.

What the hand-off costs is on the other side of it: an event for a cell
whose thread is lent takes about 15 µs longer to be answered than one
for a cell asleep (127 to 133 µs against 113 to 120 here, 125 to 133
against 112 before the rebase), since the thread has to leave a nested
guest by a signal before it can serve its own cell, where a wake is an
IPI to an idle CPU.
That is paid once a lend, by a cell that sent and waited for one cell and
then heard from another first.

Before the rebase onto the batched form, against `main` at 48230ba with
`apps/handoff` pushing its two slots by hand, the same three boots a side
gave the same picture: hello 30,867 / 29,571 / 30,893 before and 30,971 /
29,281 / 30,958 after; one doorbell a side 93,531 (93,129 to 95,619)
before and 61,541 (61,093 to 61,850) after, beside an exit of 30,935 and
30,756; two doorbells a side 102,020 and 102,019.

The spike's unexplained run. One boot of `apps/ping` with `apps/pong`
under the spike's `handoff=1` took 186 µs a round trip with 3,975 exits,
where 110 and 4,029 were usual, and did not recur in its 18 boots. It did
not recur here: 90 boots a side of ping and pong before the rebase, when
ping had no batched pass, 60 of them on the build before the kick's
barrier and the assertions on who ends a lend, and the 33 a side of the
table; the highest standing or counted pass of all 246 boots was 127.2
µs, on `main`'s `sv`. Two things bound it. First, the standing and the
counted pass take no hand-off and no wake of theirs moves: before the
rebase `sv`'s line was absent on all 90 boots of this change, and since
it the count is the batched pass's and the two pairs before it, 1002 on
every boot. None of the other doorbells both wakes a cell and ends in a
`WAIT`. The spike put off every doorbell's first wake to the doorbell's
end; this change does not. Second, the run's signature, a slow round trip
with fewer exits, is what contention for the VM's CPUs looks like on
`main`'s `sv` as much as on this one: a vCPU that was not running when
its peer's answer arrived finds the event on its queue and never rings
its `WAIT`. Ping and pong beside four `apps/hello` in one VM, six busy
threads on four CPUs, three boots a side, before the rebase: 383,969
standing with 4,028 exits, 174,325 with 4,020 and 3,984, and 175,023 with
4,009 and 4,001 on `main`'s `sv`; 192,775 with 4,013 and 4,003, 198,374
with 4,019 and 4,006, and 368,321 with 4,029 on this one. With all 18
cores of the Mac busy: 124,646 to 145,645 on `main`'s, exits down to
4,023 and 4,002, and 97,533 to 153,034 on this one, eight boots a side.
The spike's machine ran other sessions' builds beside its boots. The run
is taken to be that; it was not reproduced to the number.

After the review's first round: a kick no longer has `sv` drain the
kicked cell's ring (a recall that fell between a slot's head and its
doorbell ended the run at the doorbell, which `apps/handoff`'s borrowed
cell now provokes on every boot by ringing 100 ms after its push), and a
cell that ends on a borrowed thread frees its slot in the same hold of
the lock. The first is the rule that the change of ring-drain.md put on
`main` the same day, drains at the doorbell's store and at a parked
`WAIT`'s resume only, which this change is rebased onto and takes as it
is; the numbers of this paragraph are from before that rebase, when the
turn also drained after an access. That head against `main` at 512580a
again, turn and turn about, the machine quieter (load average 3.5):
hello 30,448 / 28,718 / 28,595 before and 28,725 / 28,842 / 28,744
after, 33 / 31 / 31 and 31 / 31 / 31 batched; ping and pong over 15
boots a side, standing 103,480 (102,000 to 115,273) and 103,783 (101,778
to 117,741), batched 96,285 (95,980 to 96,843) and 57,463 (57,072 to
58,707), counted 102,434 (101,486 to 104,065) and 102,410 (101,421 to
103,506); `apps/handoff`, an exit 30,523 and 28,715, two doorbells a
side 101,618 (97,229 to 123,608) and 103,547 (101,927 to 109,863), one
doorbell a side 96,104 (88,898 to 102,366) and 57,510 (57,218 to
60,302), the third cell's message answered in 112 / 111 / 152 µs and 126
/ 129 / 130. `apps/handoff`'s lines as in the table on 40 boots and 20
in a row. Ping and pong's line said 1002 on 16 of these 18 boots and
1001 on two, both of them boots with a slow standing pass and fewer
exits: pong was not yet waiting again when one of ping's two pairs
before the passes came, which no boot of the first 33 showed and nothing
rules out.

After the review's second round a borrowed cell that is stopped and
parks in one hold of the lock is ended (its own thread was not woken),
and `apps/handoff` has a seventh pair for it, so that its line reads
3007 taken, 2 recalled for an event, 1 ended by the lender's stop, 2 by
the borrowed cell's, on 40 boots in a row, the holder's line on 20. The
change is two compares where a lend ends and one where it begins. Ping
and pong on that head against `main` at 512580a, 40 boots a side:
standing 103,542 before and 103,743 after, batched 96,363 (95,800 to
100,167) and 57,507 (57,174 to 58,029), counted 102,292 and 102,273;
hello 28,635 and 31. A standing or counted pass slower than 112 µs, the
two threads on one CPU for it, on 3 boots of the 40 on `main`'s `sv` and
on 3 of the 40 on this one: the hand-off does not make that placement
more frequent. 1001 in place of 1002 on 3 of the 40.

Rebased onto `main` at f73f42c, the ring drained at the doorbell and at
a parked `WAIT`'s resume only: that rule replaces this change's own
first fix, so a turn no longer drains after an access either. Against
that `main`, turn and turn about, the load average 4 to 7 from other
sessions: hello 30,182 / 30,932 / 29,700 before and 31,248 / 30,793 /
29,812 after, 31 / 34 / 33 and 34 / 34 / 32 batched; ping and pong over
20 boots a side, standing 103,087 (100,105 to 115,334) and 103,339
(99,060 to 128,411), batched 91,927 (89,095 to 103,941) and 61,361
(58,710 to 62,344), counted 103,128 (99,436 to 110,793) and 104,161
(99,419 to 117,095); `apps/handoff`, an exit 30,506 and 30,954, two
doorbells a side 103,430 and 103,763, one doorbell a side 98,385 (95,602
to 99,192) and 61,757 (58,434 to 62,708), the third cell's message
answered in 119 / 112 / 112 µs and 131 / 128 / 134. `apps/handoff`'s
line on 30 boots in a row and the holder's on 15; the 28 sets of other
apps end as on that `main`'s `sv`.

Not measured: the Pi, where an exit is single-digit microseconds and a
wake a native IPI, so that the wakes are a larger share of a round trip;
more than two cells in a chain, where only the first hop is handed off.
