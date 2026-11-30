# 2026-11-07, M4 step 4, the compositor

`apps/compositor` is the compositor of docs/m4.md 4 in C: the tree per
client, the renderer, the tiles, refusals and drops.
[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), memory display.
The composite is the time from the start of the
render to the present, the whole 1280 × 800 frame cleared and drawn,
measured by the compositor with `CNTVCT_EL0`.

| Run | Result |
|---|---|
| `compositor=0 frames=2 apps/compositor apps/rects` | frames 1 and 2 hash `605d5ae9604e5eb5`: the scene, and the scene again after the refusals; composites 2,962 and 2,657 µs for the first touch of each buffer, then 506 µs; 9 frames, 6 refusals |
| two `apps/rects` | tiles of 640 × 800; frame 1 `dd58577c0b72e8bb` (one tile drawn), frame 3 `d732b30dae03ba21` (both), frame 16 `1e870964b8819bd1` after the first client's exit (its tile empty), frame 18 `82ccdb3270299fc0` after the second's (both empty); composites 469 to 2,884 µs, mean 855 over 18 frames |
| `apps/rects` with `apps/badring` | frame 2 `650af483225e5129` with the second tile's rect, frame 3 `dd58577c0b72e8bb` after the drop, the first tile unchanged; `compositor: cell 2 dropped: its ring is corrupt`, `badring: dropped as expected` |
| the refusals `apps/rects` earns | id 0, an id past the table, a parent that is the node itself, an unknown kind, a hash nobody sent, a chain deeper than the limit: each answered with its sequence number and reason, the frame after it the same scene; text one byte too long refused by the library |
| `apps/hello` | 29,270 ns per sync round trip, 31 ns per batched op (step 3: 31,133 and 31,401; `sv` unchanged by this step) |
