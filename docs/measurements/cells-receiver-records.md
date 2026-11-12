# 2026-11-11, a receiver's record in the receiving cell, listed by the endpoint, in place of four arrays by cell

What `sv` keeps for a cell that receives from an endpoint, how many of
its slots hold RECV, whether it is counted, its credits and the handle
its events name, was four arrays by cell in every object, and an offer
walked every cell at every `MSG_SEND`. It is a record in the receiving
cell's capability table now, one for each endpoint the cell holds RECV
on, named by every slot that holds it and listed by the endpoint in the
order of the cells' indices (sv/cap.h, `struct receiver`; sv/cap.c;
docs/mailbox.md 4). A delivery, which walks the cell's own table, and
`MSG_RECV` reach the record through the slot, where they indexed an
array; an offer walks the endpoint's list, and finds its place in it
again after each delivery; a capability that enters a table walks the
list once for its cell's place. Nothing a cell can see changed, and the
cell runtime is as it was.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2, 26B123); the Garden
image, Linux 7.3.3, 4 KiB host pages, 4 CPUs and 2,048 MiB, nested under
Virtualization.framework; every boot with `incognito=1`. Before: `sv`
built from main at f3915bf. After: this change, and with it the change
before it on its branch, an offer that reads its cursor once, which no
path measured here reaches. One checkout and one set of app images,
booted turn and turn about on an initramfs with either `sv`. Two
sittings: three boots a side of `apps/hello`, `apps/ping` with
`apps/pong`, `apps/handoff`, whose three passes of 1,000 are three
numbers of a boot, and `apps.pingpong`; then four more a side of ping
with pong and of handoff, seven in all. The load average was 1.9 to 3.8
and nobody was at the Mac (`HIDIdleTime` 489 s and up, read after every
boot).

| Measure | Before | After |
|---|---|---|
| `apps/hello`, sync, ns per round trip | 29,305 / 29,938 / 30,785 | 29,255 / 30,446 / 29,672 |
| `apps/hello`, batched, ns per op | 32 / 31 / 33 | 31 / 31 / 31 |
| `apps/hello`, exits | 1,001,035 | 1,001,035 |
| `apps/ping` with `apps/pong`, standing, ns per round trip, seven boots | 101,485 to 108,151, median 103,822 | 102,375 to 110,110, median 103,908 |
| the same, batched: the send and the `WAIT` in one doorbell, handed off | 58,660 to 62,343, median 59,376 | 58,059 to 61,217, median 59,399 |
| the same, counted | 101,683 to 107,004, median 104,996 | 102,167 to 109,979, median 103,976 |
| ping and pong, exits | 5,037 to 5,038 and 5,010 to 5,011 | 5,038 and 5,011 |
| ping and pong, `sv`'s line | 1002 taken on five boots, 1001 on two | 1002 taken on the seven |
| `apps/handoff`, an exit (a NOP), ns, 21 passes | 28,767 to 31,703 | 29,159 to 31,326 |
| `apps/handoff`, a round trip in two doorbells a side, ns | 101,573 to 110,127 | 102,238 to 109,746 |
| `apps/handoff`, a round trip in one doorbell a side, ns | 58,023 to 62,769 | 58,180 to 63,072 |
| `apps/handoff`, `sv`'s line | 3007 taken, 2 recalled for an event, 1 ended by the lender's stop, 2 by the borrowed cell's | the same |
| `apps.pingpong`, a round trip between two coroutines, ns | 17.47 / 17.91 / 18.27 | 18.50 / 17.62 / 18.18 |
| `apps.pingpong`, exits | 5 | 5 |
| `struct object`, bytes, of which `sv` has 512 | 152, with eight cells | 80, whatever the cells |
| a cell's capability table, bytes | 8,200 | 18,536: 258 records of 40 bytes more |
| `struct cap`, bytes | 32 | 32: the slot's link to its record is in four it had spare |

What to take from it. Nothing moved: the two columns of every row
overlap, and where a boot of one side is high, the third after in the
round trips of two doorbells, the second and third before in those of
one, the same side's other boots are not. The counts are the same to the exit
and to the hand-off; 1001 for 1002 is a pong not yet waiting at one of
the pairs before the passes, which either `sv` shows. A cell in these
runs holds RECV on one endpoint, whose list is one record long, so an
offer's walks are a step each. `apps/hello` receives nothing and shows
that a doorbell's own delivery, which scans its table and reads no
record, costs what it did; `apps.pingpong` passes its million values
inside one cell, in five exits, and shows that nothing of this is on
that path. The memory moves from the objects to the cells: 36,864
bytes fewer in the object table, 10,336 more in each cell.

Not measured: an endpoint with many receiving cells. An offer finds its
place in the list again after every delivery by a walk from the list's
first record, and a capability that enters a table walks to its cell's
place, so both grow with the cells that hold RECV on the one endpoint;
none of the programs measured has more than one, and `sv` runs eight
cells. That is the measurement of the change that raises
`SYS_CELLS_MAX`, with the walk of every cell that an offer no longer
makes at a `MSG_SEND`.
