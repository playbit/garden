# 2026-11-11, the inspector's shot of the display, the time `garden shot` takes

[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), shared with
other sessions. An instance without a window, `garden boot offscreen=1
incognito=1 compositor=0 gateway=1` with `apps/inputbench` as the
client, whose picture stands still; `garden shot` five times for each
rectangle, each a connection of its own. The time is the one `garden`
prints: from the `SHOT` record's send to the last `PIXELS` record read,
without the connection and without writing the PNG.

| rectangle | bytes | `ROWS` requests | time, five runs |
|---|---|---|---|
| 80 by 60 | 19,200 | 1 | 432 to 528 us |
| 640 by 400 | 1,024,000 | 1 | 10.3 to 10.4 ms |
| 1280 by 800, the display | 4,096,000 | 4 | 40.3 to 41.5 ms, and 57.1 ms for the first |

What to take from it: the time is the port's, about 10 ms a megabyte,
100 MiB a second, and a small rectangle is one round trip of the port
(the ping's is in docs/measurements/m6-step-1-agent-port.md). The
INSTANCE_INSPECT that copies the rows out of `sv`'s buffer, under the lock, is
inside these and was not timed apart; the whole display is 4 MB of
`memcpy`. With a window, on the device's display, a shot of the display
took 84.8 ms once, in another sitting.

`apps/hello` after the change, same sitting: 30,264 ns per round trip
by its wall time over 1,000,000 exits, 32 ns per batched op. Nothing on
the ring, the doorbell or the exit path changed: INSTANCE_INSPECT gained a case,
and a present stores which buffer it was from.

The gateway keeps a shot in 16 MiB that are outside its zeroed `.bss`
(cell/cell.ld, `.noinit`): its `.bss` is the 7.4 MiB it was, so its
start zeroes no more than before and the 16 MiB are backed by the host
only once a shot is taken. The boot to the gateway's pong was not
measured again.
