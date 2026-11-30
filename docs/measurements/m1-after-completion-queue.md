# 2026-11-06, after M1, events on the completion queue

[M1 step 7 setup](m1-step-7-ping-pong.md) with the completion queue. At send
time, `sv` copied each event to a receiver CQ page for the cell to read in
place.

| Run | Result |
|---|---|
| ping and pong, 3 runs | 117,992, 119,232 and 119,518 ns per round trip (116 before) |
| `apps/channel` alone | 57 exits, 5 ms (59 before: fewer doorbells, since three events come from one `WAIT`) |
| `apps/hello` alone | 29,144 ns per sync round trip, 32 ns batched: unchanged |

The round trip grew by two to three microseconds: the payload is copied
once more, from `sv`'s queue into the receiver's CQ page, on each leg.
`apps/channel` beside `apps/wait` showed a cell booting with an event
already on its CQ, sent before its first instruction.
