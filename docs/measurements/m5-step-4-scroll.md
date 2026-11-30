# 2026-11-07, M5 step 4, scroll by the wheel

A scroll group moved by the compositor on a wheel step, clamped to its
content, the client told after (docs/m5.md 4); `apps/list` with its
script. [Nested KVM on the M5 Max](README.md#november-2026-mac-setups), memory
display.

| Measure | Result |
|---|---|
| apps/list.input, a move and 25 wheel steps | 25 `SCROLLED` messages: twenty of 40 pixels, the clamp at the top (`0,0`) and at the bottom (`0,-1400`, a content of 2,000 in a clip of 600), the cell's own put to -400 honoured, three steps from there |
| frames | 29 composited for 2 presents by the cell: the rest were the wheel's and the cursor's; frames 28 and 29 `babf4550e986d296` and `8cc223c8878e1851` on two boots |
| a scroll frame | composites 478 to 481 µs minimum: the hundred lines of 64 glyphs, 30 of them in the clip |
| `apps/slide` with the flag | frames 121 and 122 `73e2fa96e5793556`, as in M4 step 7 |
| the deadlock rule | `apps/wait` alone still ends with `sv: deadlock`; a script with events to come or an open device holds it off |
| `apps/hello` | 30,030 ns per sync round trip, 32 ns per batched op (step 3: 29,470 and 32) |
