# 2026-11-07, M4 step 8, the compositor's numbers and the budget

`apps/scenebench` beside the compositor (docs/m4.md 7, acceptance 10 and
11): five scenes, twenty presents each, the frame messages' new
`composite_ns` for what each frame cost and the clock before each
present against the frame's shown time; alone, and with two `apps/hello`
spinning beside it as busy cells.
[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), memory display.
Composite times are of the whole 1280 × 800 frame, cleared and drawn;
"idle" is the compositor and the bench alone, "busy" with the two cells.

| Scene | Composite, idle (min, mean, max µs) | Composite, busy (min, mean, max µs) |
|---|---|---|
| an empty frame | 498, 925, 2,881 | 512, 790, 3,065 |
| 100 rects of 40 × 40, half of them translucent | 649, 1,394, 1,963 | 607, 635, 680 |
| 1,000 rects | 1,127, 1,627, 2,857 (2,220, 2,562, 2,788 in the run before the kernel's timers below) | 1,045, 1,134, 1,799 |
| a full-tile image, 1280 × 800 drawn at its size | 1,272, 1,874, 3,490 | 778, 798, 842 (426 × 800: the tile is a third with two cells beside) |
| 50 lines of 48 glyphs | 1,243, 1,877, 2,476 | 720, 735, 782 |

The busy numbers are the lower ones: with the machine idle the
compositor's vCPU sleeps between frames and wakes on whatever core at
whatever clock the host gives it, and every composite pays for that;
two spinning cells keep the host's cores up and the compositor's frames
drop by half. The max of every scene's first frame is the first touch of
the buffer's pages.

| Measure | Result |
|---|---|
| the budget, acceptance 11 | 1,000 rects in 1.6 to 2.6 ms idle and 1.0 to 1.1 ms busy, within 4 ms: damage tracking waits |
| present to shown | 15.2 to 16.7 ms mean idle, 16.0 to 16.5 busy, 5.3 ms min: a present right after a frame's message waits for the next vblank of the memory display's grid, and the sooner the message comes the longer the wait; the image scene's first present 31,023 µs idle, the first touch of a 4 MB resource's pages |
| the compositor's turn after a vblank, the kernel's timers at jiffies | idle: min 246, mean 1,990, max 3,837 µs, under 0.5, 1, 2 and 4 ms 15, 9, 27, 50 of 101; two busy cells: min 161, mean 2,212, max 3,940, 7, 11, 33, 52 of 103; and `sv` itself read the frame events 410 to 4,717 µs after their vblank, mean 2,189: the whole turn was the timerfd firing on the next jiffy, 4 ms apart at the default HZ |
| the same with `CONFIG_HIGH_RES_TIMERS` | `sv` reads the events 121 to 9,314 µs late idle, mean 591, and 34 to 754 busy, mean 204; the compositor's turn idle min 229, mean 732, max 9,582 (35, 57, 7, 1, 1 of 101: the host waking an idle vCPU), with two busy cells min 101, mean 271, max 831 (81, 22, 0, 0, 0 of 103): the priority's number |
| `NODE_PUT` | 1,584 ns per node idle, 1,078 busy, after 1,728 and 1,139 for the first thousand on the ring's fresh pages; `NODE_DELETE` 350 and 235 ns |
| `RESOURCE` per MiB | the 4,000 KiB image sent in 22,139 µs idle: 5.7 ms per MiB for the object created, mapped, filled, hashed and sent, its pages fresh; step 5's 1 MiB: 8.0 ms sent, 7.1 mapped and hashed |
| the boot with the graphics device against without | the kernel's `Run /init` at 42.7 to 46.8 ms without, 47.5 to 64.4 ms with: 5 to 18 ms of probing; sv's display open and the window on top (step 1: about 160 ms together) |
| `apps/hello`, the kernel with high-resolution timers | 30,679 ns per sync round trip, 33 ns per batched op (29,281 and 32 on the kernel before, in the same hour; step 7: 30,202 and 31) |
