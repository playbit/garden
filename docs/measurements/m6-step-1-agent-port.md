# 2026-11-08, M6 step 1, the agent port

`vzrun`'s port 1 bridged to a Unix socket, `sv`'s Channel to it,
`apps/gateway`, and `garden boot`, `ping`, `test`, `halt` (docs/m6.md 2,
3 and 9). [Nested KVM on the M5 Max](README.md#november-2026-mac-setups),
headless 60 Hz memory display.

| Measure | Result |
|---|---|
| `garden boot gateway=0 apps/gateway`, the spawn of `vzrun` to the first pong | 244 ms, the kernel's boot and `sv`'s start included |
| `garden ping -c 1000`, Mac to gateway to Mac | min 102, mean 116, max 279 µs: the socket, `vzrun`'s thread, the console port, `sv`'s read into a message, the gateway's wake and MSG_SEND, `sv`'s write, and the same way back |
| `garden test` | an unknown type, a 1,048,577-byte record and a 3-byte ping each refused with ERROR, the gateway counting 4 taken and 3 refused; the ping after them in 154 µs |
| the 1 MiB record's back-pressure | `sv` paused the port's reading 23 times while the gateway drained its queue; 1,048,664 bytes in, none lost |
| the same beside `apps/compositor` and a busy `apps/hello`, `garden ping -c 10` | min 112, mean 151, max 272 µs while hello's million round trips ran; hello exited, the run stayed up for the port, and `garden halt` ended it |
| headless runs | `apps/hello` 29,369 ns per sync round trip, 31 ns per batched op; `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/rects` frames 1 and 2 `a595d1d4f6dd2afa`; `apps/fault` its record and the run's end, as before |
