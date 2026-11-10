# 2026-11-10, a send and its WAIT in one doorbell

docs/mailbox.md 3 and its decision 19: `cell_msg_send_wait`, a `MSG_SEND`
and a `WAIT` as two slots of one doorbell, and a `WAIT` that does not
park after a refused send of its doorbell; `op_wait` and `serve` are on
the cell-to-`sv` path. Apple M5 Max (Mac17,7), macOS 27.2, the Garden
image (Linux 7.3.3) nested under Virtualization.framework, 4 KiB host
pages, 4 CPUs, every boot on a clone of the store (`incognito=1`), three
boots each. Before: `main` at 4b46383. After: this change.

| Measure | Before | After |
|---|---|---|
| `apps/ping` with `apps/pong`, standing, ns per round trip | 105,943 / 106,179 / 104,136 | 103,671 / 103,535 / 104,589 |
| the same, batched: the send and the `WAIT` in one doorbell in both cells | no call for it | 99,220 / 98,308 / 99,250 |
| the same, counted | 104,635 / 102,926 / 107,231 | 104,217 / 103,874 / 104,047 |
| ping and pong, exits per cell | 4,029 and 4,009 for 2,000 round trips: two a round trip each | 5,038 and 5,011 for 3,001: two a round trip each standing and counted, one each batched |
| `apps/hello`, sync, ns per round trip | 29,419 / 29,191 / 29,320 | 29,389 / 29,480 / 30,737 |
| `apps/hello`, batched, ns per op | 31 / 32 / 31 | 32 / 31 / 34 |
| `apps/hello`, exits | 1,001,035 | 1,001,035 |
| `apps/channel` beside `apps/wait`, exits | 242 | 257: the new checks' doorbells |

The exits of a round trip halve, four to two, and two is the floor: every
transfer between cells leaves through `sv`. The time falls by 5 µs, not
by the 58 µs two exits cost, because the two saved were not on the path:
the cells run on two CPUs, and each side's `WAIT` ran while the other
side worked. What is on the path, before and after, is two exits and two
wakes of a thread asleep on another CPU. Hello is where it was: one
compare a slot in `serve` and one in a `WAIT` that finds its CQ empty.
The after column is the head after the review's first round (the rule by
the doorbell's latest send, `cell_wait` returning the 0); the head before
it gave 96,700 / 97,826 / 96,396 batched against 105,143 / 103,816 /
107,334 standing, and hello 29,602 / 28,976 / 28,990 and 31 / 31 / 32.

The spike that led here measured the parts, on the same machine with a
prototype that is not in the tree (three boots, three passes of 1,000
round trips a boot, medians): an exit, 29.2 µs; the batched round trip,
98.2 µs; the same with both cells' threads pinned to one CPU, 63.1 µs,
and today's two-doorbell round trip pinned so, 121.3 µs, its four exits
in a row; the batched round trip with `sv` running the receiver's vCPU
on the sender's thread in place of the wake, 58.8 µs on any placement.
So a wake across CPUs is about 20 µs here, (98.2 - 58.8) / 2, an IPI
through the Mac's hypervisor, and a switch on one CPU about 2.4. A call
op, the caller parked until the callee's reply, was 102.1 µs with the
callee woken on its own thread and 62.6 with the caller's thread running
the callee's vCPU: nothing the batched form does not reach without the
op. On a Raspberry Pi an exit is single-digit microseconds and a wake a
native IPI; neither is measured.
