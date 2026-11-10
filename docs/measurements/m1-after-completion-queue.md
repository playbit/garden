# 2026-11-06, after M1, events on the completion queue

The ring gained its completion queue (docs/m1.md 2.3): `sv` writes each
event into one page of the cell's CQ at send time and the cell reads it
in place. Same machine and image as M1 step 7.

| Run | Result |
|---|---|
| ping and pong, 3 runs | 117,992, 119,232 and 119,518 ns per round trip (116 before) |
| `apps/channel` alone | 57 exits, 5 ms (59 before: fewer doorbells, since three events come from one `WAIT`) |
| `apps/hello` alone | 29,144 ns per sync round trip, 32 ns batched: unchanged |

The round trip grew by two to three microseconds: the payload is copied
once more, from `sv`'s queue into the receiver's CQ page, on each leg.
`apps/channel` beside `apps/wait` showed a cell booting with an event
already on its CQ, sent before its first instruction.
