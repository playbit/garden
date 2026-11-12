# 2026-11-11, an EXITED owed to init when its queue is full: what a cell's end and a message cost

docs/m6.md 5: an `EXITED` that init's boot queue has no room for is owed,
the ended cell kept in its slot until the queue takes it, where `sv`
ended the run. Nothing on the ring, the doorbell or the exit path of a
running cell changed. Two places on the way of a message and of a cell's
end did: every message that leaves an endpoint's queue for a completion
queue now calls `sv_queue_left`, which returns at once unless an exit is
owed and the endpoint is init's; and the thread that ends a cell's last
turn looks at one more field before it makes the slot free. The usual
machine (docs/measurements/README.md): Mac17,7, Apple M5 Max, macOS
27.2; the Garden image, Linux 7.3.3, 4 KiB host pages, 4 CPUs and
2,048 MiB, nested under Virtualization.framework; every boot with
`incognito=1`. Before: `main` at 737b874. After: this change on it. One
build of the images, read from the share and the same bytes for both,
and an initramfs for each `sv`, booted turn and turn about in one
sitting, so a row's two columns differ by `sv` and nothing else. The
load average was 4.0 to 4.5: other sessions ran on the Mac.

| Measure | Before | After |
|---|---|---|
| `apps/hello`, sync, ns per round trip | 29,058 / 27,964 / 28,903 | 28,926 / 27,976 / 31,348 |
| `apps/hello`, batched, ns per op | 30 / 30 / 31 | 30 / 30 / 34 |
| `apps/ping` with `apps/pong`, standing, ns per round trip | 110,809 / 99,781 / 102,348 | 104,041 / 102,276 / 105,021 |
| the same, batched | 56,526 / 56,542 / 57,382 | 56,419 / 56,977 / 60,922 |
| the same, counted | 104,498 / 100,789 / 101,608 | 102,000 / 102,985 / 108,523 |
| `apps/churn` alone, the cell's wall time, ms, seven boots | 2,075 to 2,254, median 2,189 | 2,086 to 2,265, median 2,199 |
| `apps/churn` under init (`first=1`), the same | 2,065 to 2,254, median 2,171 | 2,097 to 2,302, median 2,141 |

`apps/churn` makes and drops 4,016 objects and 2,000 Channels and then
spawns 170 cells one after another, each ending before the next is
made: its wall time is `sv`'s `exit` line for the cell. Alone it runs in
the bare form, where nobody hears an end; under init every one of the
171 ends is an `EXITED` on init's boot queue, which init reads as it
comes, so none was owed: the row is what the path costs when nothing is
owed, which is what the init that ships met in every run made.

What to take from it: every row is within what a boot moves it by. The
third boots of `apps/hello` and of `apps/ping` in the after column, a
minute apart, were the slowest of the sitting in four of the first five
rows at once, the batched ops among them, which no line of this change
is on: that is the Mac and not `sv`. No row of the current numbers
moved.

Not measured: an end whose `EXITED` is owed, and a start that finds its
slot kept. Eight cells do reach both, since slots are used again and
the ends are not bounded by the cells: with init made to spend 20 ms on
each `EXITED`, `apps/churn` under it owed 136 of its 171 ends on the
queue of 16 and the completion queue of 16 as they are, every one told
in order (the review's run; and a build that owes on purpose, init's
queue full at 2 messages and its completion queue at 1, ran the same
programs to check the order and the count of what init hears). The init
that ships was not seen to fall that far behind. Those runs' times mean
nothing, with an init that waits on purpose; what an owed end costs is
to be measured with the step that raises the limit and its test of many
cells. Nor a Raspberry Pi 5.
