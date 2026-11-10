# 2026-11-07, M4 step 2, the Display object and apps/framebuffer

`compositor=0` gives `apps/framebuffer` the Display as the capability in the first
message on its boot endpoint; it maps both frame buffers, paints a moving
gradient into the one the display is not showing, presents it and waits
for `SYS_EVENT_FRAME`, sixty times; `frames=3` makes `sv` write the first
three presented frames as PNG files and print their hashes (docs/m4.md 2,
8 step 2). The times are the cell's, from `CNTVCT_EL0`. Same machine and
image as step 1; the Garden kernel with epoll and timerfd.

| Run | Result |
|---|---|
| frame intervals, the device | 16,678 and 16,679 µs for 58 of 59, one of 33,356 |
| frame intervals, the memory display | 16,666 µs for every frame but one of 33,333 |
| the present's doorbell, no dump, the memory display | 33 to 174 µs, mean 73 |
| the present's doorbell, no dump, the device | 108 to 718 µs, mean 247: the 4 MB copy into the scanout buffer and the atomic commit |
| the present's doorbell, a dumped frame | 20 to 24 ms: the conversion, the hash and 3 MB of PNG to the share, inside the doorbell |
| the first paint of a buffer | 2.5 to 2.9 ms with the buffers in whole blocks; 15 and 28 ms when the memslot ended inside a block |
| a later paint of 1280 × 800 | 0.25 to 2.5 ms |
| the dumped frames' hashes | `8f5b8ab82faca18a`, `aa3bf43029438a4b`, `78acfeba66dbff0f`, the same headless, on the device and over three boots |
| `apps/framebuffer` | sixty frames in 1.02 to 1.08 s, exit 0, 672 exits (789 with the dumps) |
| `apps/hello`, `apps/ping` with `apps/pong`, `apps/space`, `apps/board`, `apps/channel` with `apps/wait`, `apps/race` | 30,109 ns per sync round trip; 102,389 ns per round trip; the rest unchanged |

The first form of this step mapped the device's dumb buffers into the
holder so that `sv` would copy nothing, and the host refused the
memslot with `EINVAL`: its KVM takes a cacheable `PFNMAP` mapping as a
memslot only where the hardware has stage-2 forced write-back, which the
nested host lacks and so does the Cortex-A76. So the holder's buffers
are `sv`'s own memory and a present copies 4 MB into the scanout buffer,
about 0.2 ms of the 0.25 ms a present costs on the device. The buffers
are whole 2 MiB blocks: a memslot that ends inside a block gets that
block in 4 KiB pages, a nested fault each, and the first paint of such a
buffer took 15 and 28 ms. The one long interval is the second or third
frame, where the dump's 20 ms inside the present pushed the next present
past a vblank. `sv` is 65,744 bytes.
