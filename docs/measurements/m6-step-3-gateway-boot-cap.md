# 2026-11-09, M6 step 3 follow-up, any cell beside the gateway

`sv` wired the boot Channel of docs/m1.md between cells 0 and 1 whenever
there was no compositor, and so overwrote the gateway's boot capability
with the Channel's end when the gateway was one of them: the gateway's
first event, the AGENT message on the endpoint `sv` had given it, was
then "a message on an endpoint the gateway does not hold" and it ended
before the other cell had done anything. Now the Channel is not wired
when cell 0 or 1 is the gateway, and `cell_set_boot_cap` dies on a
second boot capability.
[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), offscreen,
incognito.

| Measure | Result |
|---|---|
| `garden boot gateway=1 apps/counter apps/gateway` before | the gateway `FAILED` at 20 ms, `sv: all cells exited`, the boot refused as "vzrun exited before the gateway answered" |
| the same after | up in 321 ms, pong in 155 µs; no boot channel line; the gateway held its three objects; `counter: 2 at generation 11`; the counter's `EXITED` arrived during the boot; halted |
| `gateway=2 apps/ping apps/pong apps/gateway` | the boot Channel wired between 0 and 1 as before; 1,000 round trips in 100 ms, both ok, under the gateway; halted |
| `./run.sh apps/ping apps/pong`, no gateway | unchanged: the Channel, 1,000 round trips in 101 ms |
| `garden_boot {images: [counter, gateway], gateway: 1}` through the server | up in 294 ms, pong in 137 µs, the counter's line in the console, the halt in 108 ms |
| the assertion under slot reuse and a client | the desktop, `apps/counter` loaded twice into slot 2 (2 at 11, then 3 at 12 on the clone), then `apps/clicker` as a client in the same slot with its first frame 9.3 ms after the load: no assertion fired, since the boot state is rewritten before any capability on both the create and the restart paths |
| headless runs, the real store | `apps/hello` 39,455 ns per sync round trip (the host busy; nothing on the ring path changed), 34 ns per batched op; `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/rects` `a595d1d4f6dd2afa`; `apps/typer`'s 32 keys and "Hello Garden"; `apps/fault` its record and the run's end; `garden test`'s three refusals and a pong in 68 µs |
