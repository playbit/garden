# 2026-11-07, M4 step 3, what the Mac window shows

A report of about 30 frames a second in the window, against the 60 the
cell measures. [Nested KVM on the M5 Max](README.md#november-2026-mac-setups),
120 Hz screen.

`apps/deadline`: the cell presents 120 frames at each of nine delays
after the previous vblank, and counts how many were shown at the next
vblank. Every present made it, the one 16,359 µs after the vblank (320
µs before the next) included: the host takes a frame at once.

| Presents after the vblank | Shown at the next vblank | One later | The longest wait |
|---|---|---|---|
| 3,084 µs (asked 0: the paint) | 120 | 0 | 16,679 µs |
| 4,831; 8,484; 10,386; 12,370; 13,356; 14,345; 15,353 µs | 120 each | 0 | 16,679 µs |
| 16,359 µs (asked 16 ms) | 120 | 0 | 16,679 µs |

A copy of `vzrun` that walks the `VZVirtualMachineView`'s layers after
1.5 s and samples them 2,000 times a second: the view is an
`NSViewBackingLayer` with one `CALayer` whose contents is an `IOSurface`.
How often that surface object changes, per second, while
`apps/framebuffer` presents:

| The guest | Contents changes a second | Seed changes a second |
|---|---|---|
| 1280 × 800, two scanout buffers, the cell at 16,678 µs per frame | 29 to 30 | 14 to 15 |
| 640 × 400, two scanout buffers | 29 to 30 | 15 |
| 1280 × 800, one scanout buffer (no `SET_SCANOUT` per frame) | 29 to 30 | 14 to 15 |
| 640 × 400, one scanout buffer | 30 | 15 |
| 1280 × 800, the mode blob at 120 Hz: the cell at 8,339 µs per frame | 30 | 15 |

So Virtualization.framework presents the guest's display 30 times a
second whatever the guest does, on a screen that does 120. The guest's
side is as it should be: the kernel's virtio-gpu driver (7.3) completes
a page flip at the next tick of its own vblank timer at the mode's rate
(`DRM_CRTC_VBLANK_TIMER_FUNCS`), after the flush's fence, which the
host signals within the 320 µs above; `sv` reads the flip event from
the KMS descriptor in its `epoll` loop; the only timer in sv/display.c
is the memory display's. Decision 17 in docs/m4.md 9.

The same from the window server's side, with Instruments on the command
line: `xcrun xctrace record --template 'Animation Hitches' --time-limit
12s --output vz.trace --launch -- _build/vzrun <the run.sh line, with
absolute paths> display=1`, then `xcrun xctrace export --input vz.trace
--xpath '/trace-toc/run[@number="1"]/data/table[@schema="metal-io-surface-access"]'`
and a count of the rows whose surface is 1280 × 800: they are all the
`WindowServer` reading the VM window's two `IOSurface`s to composite
it, and it read them 19 to 30 times a second (25, 24, 25, 30, 23 and 19
in the seconds of the run) while the cell presented 60. `vzrun` itself
commits its layer tree ten times in the run: the frames do not pass
through it. The Metal HUD (`MTL_HUD_ENABLED`, tools/macos-metal-debug.sh)
has nothing to attach to, since the view's layer is not a Metal layer.

Two settings tried afterwards. The framework's scanout configuration
has only a width and a height: there is no refresh rate to ask for
(`VZVirtioGraphicsScanoutConfiguration` in the macOS 27 SDK; no
`VZVirtioGraphicsDisplayConfiguration` exists). The view's
`automaticallyReconfiguresDisplay` makes the guest's display the window's
pixels, 2560 × 1600 on this screen, with the cell's frames 16,669 µs
apart, and the window's surface still changes 30 times a second; `vzrun`
does not set it, since `sv` reads the mode once and a live resize would
reconfigure the display under it.
