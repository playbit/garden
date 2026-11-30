# 2026-11-07, M5 step 5, the input numbers

`apps/inputbench` beside the compositor (docs/m5.md 7, acceptance 6): 12
and then 1,000 rects that ask for input, a script of 50 moves and 10
clicks over each; the compositor's summary with its hit tests and its
input-to-screen time.
[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), memory display.
Idle: compositor and bench alone. Busy: two additional `apps/hello` cells.

| Measure | Idle (min, mean, max µs) | Busy (min, mean, max µs) |
|---|---|---|
| a record's time to the cell's reading of its pointer message, 12 rects | 150, 392, 743 over 61 | 113, 149, 227 over 61 |
| the same, 1,000 rects | 212, 468, 948 over 131 | 109, 171, 304 over 104 |
| a click's record to the frame that shows the rect turned, the cell presenting at once | 2,402 to 4,831, 10,541 to 11,997, 18,938 over 11 each | 2,888, 9,862, 16,232 |
| the compositor's hit test, up to 1,000 nodes walked | 0, 29, 189 over 122 | 0, 4, 80 over 122 |
| input to screen: a move's or a wheel's record to the vblank of its frame | 1,954, 10,852, 18,962 over 122 | 2,832, 9,668, 16,241 over 122 |
| the same for `apps/list`'s wheel, a step every 50 ms | 15,119, 15,469, 15,836 over 26: every step lands at the same place of the period |

The path costs under half a millisecond; what a person sees waits for
the next vblank, which the memory display's grid makes 2 to 19 ms and
10 on average. Busy cells beside the compositor shorten every number,
as M4 step 8 found: an idle host wakes a sleeping vCPU slowly.

| Also | Result |
|---|---|
| `apps/rects`, `apps/slide`, `apps/board` | frame 1 `a595d1d4f6dd2afa`, frames 121 and 122 `73e2fa96e5793556`, the view up 180 frames: as in M4 |
| `apps/hello` | 28,614 ns per sync round trip (step 4: 30,030) |
| the boot's cost of USB | M5 step 1: 537 KB of kernel, about 10 ms before init |
