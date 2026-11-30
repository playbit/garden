# 2026-11-07, M4 step 7, text and the board's view

The runtime's font (cell/font.c, 95 cells of 8 × 16, a 760 × 16 atlas),
text nodes in the compositor, and the board's view (docs/m4.md 8 step
7). [Nested KVM on the M5 Max](README.md#november-2026-mac-setups), memory
display.

| Run | Result |
|---|---|
| the font as a resource | 48,640 bytes, mapped and hashed by the compositor in 336 to 364 µs |
| `apps/slide` with twenty text lines of 48 glyphs | 120 frame messages, intervals 16,666 µs every one; composites 483 to 3,147 µs, mean 764 over 123 frames (the lines were rects alone in step 6: mean 1,099, the same frames with fewer fills); frame 121 and the rest frame 122 `73e2fa96e5793556`; two boots' 125 hashes the same |
| `apps/board` with six messages, `frames=3` | six 64 × 64 thumbnails, each mapped and hashed in 111 to 121 µs; composites 518 to 2,919 µs, mean 610 over 181 frames; the view up 180 frames, the cell 3,216 ms |
| the next boot, seven messages | the six older thumbnails hash as they did (`ac231a5e99777908`, `0728595898f82c92`, `f1efbdac42d36cc4`, `ff1650df2ccc2d73`, `b35648822421fa55`, `764dadbc9a8469a8`), one new; the compositor, fresh, maps each once |
| `apps/rects` after the change | frame 1 `a595d1d4f6dd2afa`, as in step 5 |
| `apps/hello` | 30,202 ns per sync round trip, 31 ns per batched op (step 6: 29,129 and 31; `sv` unchanged by this step) |
