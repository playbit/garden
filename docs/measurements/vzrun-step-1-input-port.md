# 2026-11-07, vzrun step 1, the input port

The Mac's keyboard and pointer as records on a port of a virtio console
device, written by `vzrun`'s own view over the framework's, in place of
the USB devices of M5 step 1 (docs/vzrun.md 2).
[Nested KVM on the M5 Max](README.md#november-2026-mac-setups).

| Measure | Result |
|---|---|
| the kernel's image | 4,651,016 bytes, from 5,122,056 with USB, HID, evdev and sysfs: 471 KB less (540 options, 484 of them y) |
| the kernel's `Run /init` with the window | 65.2 to 81.1 ms, against 57.7 to 65.4 with USB and 47.1 without the window: the console device's probe about where the controller's was |
| the port | `/dev/vport5p0`, found at `sv`'s first look, since the console device probes before init; the first four virtio devices are the serial console, the block device, the share and the entropy, the fifth the graphics device |
| headless runs | `apps/clicker`'s script as before, frame 200 `dc8f576116b3719d`; `apps/hello` 28,630 ns per sync round trip |

A scripted record's time is the script's own from here on, not the
delivery's: a dumped run's presents held the script's timer back by up
to 20 ms, and `apps/clicker`'s line, which rounds a click's time from
its first message to 10 ms, flipped a glyph between boots. With the
script's time frame 200 is `dc8f576116b3719d` on every boot, dumped or
not, and `apps/inputbench`'s "record to the cell's message" now counts
the delivery's lateness too: 333 to 1,087 µs, mean 771, idle, over 12
rects, and 424 to 1,358, mean 808, over 1,000.
