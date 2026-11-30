# 2026-11-07, vzrun step 2, the display device

`vzrun`'s own virtio-gpu device (docs/vzrun.md 1) in place of the
framework's graphics device and view: the frames through a Metal layer
on a `CAMetalDisplayLink`, the EDID's one timing at the screen's rate.
[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), built-in
screen, 120 Hz, scale 2.

| Measure | Result |
|---|---|
| the mode the kernel's driver takes | `sv: display: 1280x800 at 120 Hz`, from the EDID (`-virgl +edid`, one scanout, no capsets); its vblank timer at that rate |
| `apps/framebuffer`, 300 frames | intervals 8,333 µs min and mean, 8,334 max over 299 (16,666 on the framework's device); paints 592 to 3,076 µs; presents 120 to 878 µs; `sv` read the frame events 41 to 2,035 µs after their vblank, mean 608 |
| the device's side of that run | 301 transfers, 301 flushes, 0 dropped, 0 bad commands |
| `apps/compositor` with `apps/clicker`'s script, and with `apps/slide` | 245 transfers and 245 flushes each, no bad command: the driver's flips between the two buffers, the scanout set per flip, the damage transferred; composites mean 1,205 and 1,228 µs, turns after a vblank mean 790 and 742 |
| the kernel's `Run /init` with the window | 65.3 to 65.6 ms over three boots, against 65.2 to 81.1 with the framework's device in step 1 and 47.2 without a window; the device probes in 0.9 ms, `virtio-gpu-pci detected` to `Initialized virtio_gpu` |
| headless runs | `apps/rects` frames 1 and 2 `a595d1d4f6dd2afa`, `apps/slide` frames 121 and 122 `73e2fa96e5793556`, `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/hello` 28,640 ns per sync round trip, 31 ns per batched op |
| the presents on screen | not measured: the Mac's screen was locked for every run (`loginwindow` the frontmost process), so the window server displayed no window; the display link ticked at 60 Hz and stopped once the layer's three drawables were presented and never shown, and a plain Metal window outside `vzrun` did the same. The first run on an unlocked screen gives this number (docs/vzrun.md 5, step 2) |

`apps/clicker` and `apps/typer` count 240 frames for their four seconds,
which at 120 Hz are two: the scripted clicker on the device heard 12 of
its 16 messages before it exited. The scripts are headless at 60 Hz and
unchanged; a hand on the window gets two seconds until the two apps
count time instead of frames. (They do since the next change: four
seconds of the display's period from the info message, 240 frames at
60 Hz as before, 480 at 120; the scripted runs' hashes are the same.)
