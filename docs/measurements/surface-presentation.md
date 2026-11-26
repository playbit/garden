# 2026-11-25, M7 Stage B, GPU surface presentation modes and headroom

Apple M5 Max (Mac17,7), macOS 27.2, Studio Display XDR at 120 Hz,
16 KiB Mac pages. Garden ran Linux 7.3.3 with 4 KiB pages, four vCPUs,
2,048 MiB and nesting disabled. The baseline was `a605fe9b`.

| GPU ring payload | Before | After |
|---|---:|---:|
| Surface state on open or change | 20 bytes | 28 bytes |
| Same frame including header and padding | 32 bytes | 40 bytes |
| Vsync payload | 16 bytes | 16 bytes |

An idle owner made one request to open the surface and requested no
ticks. A test runner fed AppKit screen notifications with headroom of
2.25, 2.25 and 1.5 times SDR white. The owner received both changes.
The runner handed out zero drawables. The physical screen reported
3.33 times SDR white when the owner opened the surface.

`gpugradient` ran in an 800 × 600 point window on the shared Mac. In
each round the baseline ran first, followed by the new build. Each run
presented 60 warm-up frames and 1,200 counted frames. The first run of
the new build reported a change from 1.0 to 3.33 times SDR white on the
physical display. The surface was configured once.

| Screen ticks without a frame over 1,200 frames | Before | After |
|---|---:|---:|
| First round | 425 | 590 |
| Second round | 551 | 405 |

The baseline window reported one sleep in the second round. All four
runs exceeded the M7 cadence budget of four missed ticks. Each averaged
609 bytes per frame on the GPU ring, including warm-up.

One baseline boot and two boots with the change measured the syscall
ring with `tests/hello` on the shared Mac. Each boot ran a million
synchronous NOPs and a million batched NOPs.

| Elapsed per operation | Before | After |
|---|---:|---:|
| Synchronous round trip | 25,135 ns | 24,679 and 24,523 ns |
| Batched NOP | 28 ns | 29 ns in both boots |
