# 2026-11-08, vzrun step 3, the presents on the screen

Ran `./run.sh compositor=0 display=1 _build/apps/framebuffer.bin` manually on
the unlocked Mac's built-in 120 Hz display. Used the final `vzrun` present
count.

| Measure | Result |
|---|---|
| `apps/framebuffer`, 300 frames, on the screen | 301 transfers, 301 flushes, 0 dropped; 300 presented of 324 ticks at 120 Hz, 119.3 a second over 2.5 s; 0 bad commands. Every frame the cell presented was blitted into a drawable and presented, one per tick of the display link; the 24 ticks without a present are the boot's before the first flush and the end's after the last |
| the framework's view, for the record | 30 a second whatever the guest did (m4-step-3-mac-window.md, docs/m4.md decision 17) |

Cell vblank and window presentation tracked the display rate.
[Step 2](vzrun-step-2-display-device.md) has the boot and headless
measurements. This run excluded interactive Clicker, Typer and List (acceptance
2), and Slide's hashes on a 60 Hz display (acceptance 5).
