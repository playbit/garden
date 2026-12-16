# 2026-12-16, Sketch, drawing and reopening one sheet

I ran Sketch on 14c0fea3 plus this change with the standard `gmake` build.
The [usual M5 Max Garden VM](README.md#the-usual-machine) ran EL0 cells
with four vCPUs, 2,048 MiB and a writable disk. All timed series completed.
Times use the guest counter. Sizes count line segments at open, including
dots. One gesture can add many segments.

## With a window

| Segments | First frame, ms (range) | Press to frame, ms (p95) | Commit, ms (p95) |
|---:|---:|---:|---:|
| 0 | 16.63 (11.97–43.33) | 29.35 (35.75) | 10.58 (14.77) |
| 256 | 21.75 (12.65–22.40) | 27.10 (36.31) | 10.52 (18.10) |
| 4,096 | 28.30 (26.48–34.06) | 27.40 (35.17) | 9.94 (14.90) |
| 32,768 | 97.47 (92.08–104.87) | 29.70 (35.11) | 11.45 (18.21) |
| 65,280 | 183.06 (177.39–188.27) | 29.24 (42.98) | 9.49 (31.73) |

Medians of five opens and 50 gestures per row. One offline boot with
the compositor, gateway, GPU, a 1 TiB sparse store and an offscreen
1,280 × 800 display at 60 Hz. Five independent labels each went through
these sizes in order. Between opens a temporary G entry under the same
label filled the history to the next size with horizontal 20-pixel
segments of radius three and committed it. At each size, inject ten
press, move, move, release sequences with the blue pen. Start at
(790, 225 + 20 × i), move by (25, 5) then (25, −5). Wait for the frame
and commit and pause 60 ms between gestures.

Temporary probes in a copy of Sketch timed the first statement of
`sketch.main` through the first `MsgFrame`, the canvas press through the
frame reply for the first image published after that press, and
`commit paper` through return. Startup before main, including opening
the persistent root, is outside the first interval. Frame replies
measure compositor acknowledgement. Physical scanout and input delivery
before the handler are outside these times. The short gestures can
include the synchronous save before the frame. Logging after the save
can also delay that frame.

The median press reached a frame in under 30 ms at each size. At 65,280
segments the 95th percentile commit alone took nearly two 60 Hz frame
intervals. Rebuilding the picture dominates the growth in opening time.
Segment length and pen thickness matter for replay.

## Across boots

After `gmake`, run `python3 tests/sketch-history.py`. Repeat five times.
Each run boots the [G test](../../src/tests/sketch_history.g) six times
on one fresh 256 MiB disk. It drives Sketch's drawing coroutine, pointer
handler and rasterizer without a display.

| Segments | Replay, ms (range) | Draw 16, µs (p95) | Lift, ms (p95) |
|---:|---:|---:|---:|
| 0 | 1.79 (1.77–1.96) | 124.5 (148) | 8.61 (9.33) |
| 256 | 2.57 (2.42–2.93) | 128 (200) | 8.67 (14.80) |
| 4,096 | 11.09 (10.21–12.41) | 143.5 (178) | 8.76 (14.30) |
| 32,768 | 70.93 (68.66–73.51) | 175.5 (232) | 8.58 (13.02) |
| 65,280 | 141.29 (136.69–145.19) | 248 (295) | 8.87 (17.54) |
| 65,536 | 142.44 (138.57–148.86) | read-only | read-only |

Replay times `client.begin`, from clearing the pixel buffer through
painting the last batch. Each median covers five boots. At each writable
size take eight samples per boot, 40 per row. Draw 16 includes a dot and
fifteen horizontal 20-pixel segments at radius three, each sent to the
service, received and painted before the next. Lift includes the save and
a second, clean lift on the unbuffered Channel to wait for completion.
The remaining edits to reach the next size are outside the timed samples.
Both tables use nearest rank for p95.
