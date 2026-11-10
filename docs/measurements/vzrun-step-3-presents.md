# 2026-11-08, vzrun step 3, the presents on the screen

The number step 2 could not take: `./run.sh compositor=0 display=1
_build/apps/framebuffer.bin` run by hand on the unlocked Mac, the window
on the built-in 120 Hz display. `vzrun`'s last line is the count.

| Measure | Result |
|---|---|
| `apps/framebuffer`, 300 frames, on the screen | 301 transfers, 301 flushes, 0 dropped; 300 presented of 324 ticks at 120 Hz, 119.3 a second over 2.5 s; 0 bad commands. Every frame the cell presented was blitted into a drawable and presented, one per tick of the display link; the 24 ticks without a present are the boot's before the first flush and the end's after the last |
| the framework's view, for the record | 30 a second whatever the guest did (m4-step-3-mac-window.md, docs/m4.md decision 17) |

Decision 17 of docs/m4.md is closed: the Mac window shows the cell's
frames at the screen's rate, and the cell's vblank is the screen's.
The boot and the headless numbers are step 2's entry. Not measured:
acceptance 2, a hand on `apps/clicker`, `apps/typer` and `apps/list`
over the window, and acceptance 5, `apps/slide`'s hashes on a 60 Hz
screen, where the device's mode is the memory display's.
