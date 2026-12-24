# 2026-12-22, Balloons A–Z and touch input

M5 compositor input and M7 acceptance 6–8. Physical Raspberry Pi 5
Model B Rev 1.0, 8 GB, Active Cooler, Touch Display 2 at 1280 × 720.
Garden Linux 7.3.10-garden-pi5, 4 KiB pages, no nesting. One-shot
development boot with native Dawn, V3D GLES and direct KMS.

Open `balloons.main` from Home and go fullscreen. The app now
uploads 26 letter meshes at startup and draws up to three per frame.
Each new balloon takes the next letter, skipping either other visible
letter on wraparound. The [three-letter run](pi5-letter-balloons.md)
used the same resolution.

Over paired Ethernet, inject a mouse move to (42, 261), a touch tap
at the same point, a key and another mouse move there. Read the scene
tree after each. The cursor was visible, hidden, hidden and visible.
It stayed hidden through touch down, drag and release. This exercises
the compositor with injected events, bypassing the panel driver.

Then leave the app animating without input. Between two debug stats
requests timed on the Mac, KMS completed 1,802 flips in 30.014 s
(60.04/s) with zero readbacks. The last 256 flip intervals had a
16.656 ms median, 16.663 ms p99 and 16.667 ms maximum. Take captures
outside the interval. These counters measure presentation only.

## Host control

Apple M5 Max, macOS 27.2, 16 KiB host pages, one headless Garden
Linux 7.3.3 VM, no nesting. One `tests/hello` run each before and
after adding the pointer source in the existing input record.
One million synchronous operations averaged 1,020 and 1,015 ns
respectively. Batched operations averaged 5 ns both times.
