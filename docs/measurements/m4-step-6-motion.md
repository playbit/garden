# 2026-11-07, M4 step 6, frames and motion

`apps/slide` beside the compositor,
[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), memory display.
The compositor drew every frame of the one-second ease-out and two-second
linear scroll.

| Run | Result |
|---|---|
| `apps/slide`, no dumps | 120 frame messages for the two seconds, numbers 2 to 121 consecutive, every interval 16,666 µs, none off the period by more than 2 ms; composites 561 to 2,831 µs, mean 1,099 over 123 frames |
| `frames=125`, twice | the 125 hashes the same on both boots; frame 121, the motion's last, `b10c90ef1eee62f4`, and frame 122, the mover put at its target without motion, the same; with a dump inside every present 26 of the 120 intervals were a period late, as expected |
| `apps/rects` after the change | frame 1 `a595d1d4f6dd2afa`, as in step 5 |
| `apps/hello` | 29,129 ns per sync round trip, 31 ns per batched op (step 5: 28,945 and 31; `sv` unchanged by this step) |
