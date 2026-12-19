# 2026-12-18, UI icon atlas on first use, frame time and bytes

Garden `89ae5903` and this change, same compiler and generated icon
runs. Apple M5 Max, macOS 27.2, 16 KiB host pages. Virtualization.framework
with four vCPUs, 2 GiB, Garden Linux 7.3.3 with 4 KiB pages, EL0 cells,
no nesting. A disposable store per boot, standalone compositor, GPU
and a 1280 × 800 memory display.

## Remote window

A temporary G client drew a 20-unit square. On frame five it added
a black File and a white Circle with hover and press states, repeating
the description four times with `ui.again`. It kept the same scene
for two frames, removed the icons for one and restored them. A second
version drew the icons on frame one with the same four passes.

The guest read `cpuTicks` before `ui.window`, after it returned,
after `ui.frame` and after handling the frame acknowledgement.
Frame one includes opening. Later frames start just before `ui.frame`.
The acknowledgement includes waiting for the display. Times are
microseconds, median (minimum–maximum) of seven alternating pairs
of boots per version.

| Interval | Before (µs) | After (µs) |
|---|---:|---:|
| First frame without icons, through submission | 25,153 (20,573–41,283) | 27,856 (18,245–38,997) |
| Same, through acknowledgement | 67,654 (64,637–90,191) | 75,559 (62,129–92,163) |
| Frame five, first icons, through submission | 35 (27–47) | 1,770 (1,607–2,196) |
| Same, through acknowledgement | 16,687 (12,669–40,237) | 16,707 (15,468–35,237) |
| Frame six, unchanged, through submission | 31 (22–64) | 23 (17–36) |
| Frame nine, icons restored, through submission | 28 (22–38) | 31 (24–45) |
| Compositor hash check for the late-icon client | 950 (883–1,265) | 1,203 (948–2,012) |
| First frame with icons, through submission | 26,488 (18,783–43,869) | 22,930 (20,952–38,356) |
| Same, through acknowledgement | 71,938 (57,252–87,290) | 70,692 (64,799–87,582) |

Cold starts varied by tens of milliseconds. These runs do not establish
an improvement in time to display. To isolate the kit's work, another
seven alternating pairs per version started the first interval just
after decoding the size reply in `windowon`, before `start` and any
atlas work. All four series completed.

| Size reply to first submission | Before (µs) | After (µs) |
|---|---:|---:|
| Icons first appear on frame five | 2,230 (1,708–2,512) | 40 (32–59) |
| Icons on frame one | 1,915 (1,683–4,989) | 1,980 (1,647–2,400) |

A client that needs icons still pays for them once. A client that
never needs them avoids both the build and the compositor check.

## Image ownership and traffic

| Workload | Before | After |
|---|---|---|
| No reachable icons, `tests.color_atlas` binary | 380,748 B | 334,748 B |
| Client with icons on frame five, binary | 308,356 B | 309,028 B |
| Atlas Memory on open | 1 × 2,621,440 B | 0 B |
| Remote atlas messages through four icon-free frames | 1 | 0 |
| Additional messages on frame five | 0 | 1 |
| Additional messages on repeat, removal and return | 0 | 0 |

`_build/lang check src tests.color_atlas.main` went from reaching
`icons.asset`, the five run tables and their expander to reaching
no function in `std.ui.icons`. The emitted C went from two
`SYS_OP_MEM_CREATE` sites to just the 1 MiB ring. The compositor
logged one atlas before the change and none after for this client.

Allocation counts use the single 2,621,440-byte `memcreate` in
[`icons.asset`](../../src/std/ui/icons.g) and the number of acquired
assets. The counts measure requested Memory. They exclude resident page accounting.
Each remote admission transfers a Memory capability for 1024 × 640
RGBA8 pixels. The pixel bytes do not pass through the ring. The
compositor verifies the hash. Local Home admits the same image
directly, with no resource message.
