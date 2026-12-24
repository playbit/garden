# 2026-12-22, windowed Balloons beside Home

M7 acceptance 6–8. Physical Raspberry Pi 5 Model B Rev 1.0, 8 GB,
Active Cooler, Touch Display 2 in landscape at 1280 × 720. Native
Linux 7.3.10-garden-pi5 with 4 KiB pages, no nesting. One-shot
Garden boot, RAM store, native Dawn on V3D GLES and direct KMS.

## Workload

Open `balloons.main` in Home's Source view, scroll to Run and
leave the 560 × 656 window at the right of the rail. Wait three
seconds after launch. Count KMS flips between paired Ethernet stats
requests using elapsed time on the Mac. Take screenshots separately.
The earlier [A–Z measurement](pi5-alphabet.md) used fullscreen.

On 39e17df16 a canvas anywhere on the rail prevented the split,
repainting Home with each balloon frame. With the split, a canvas
above the stationary rail forces the raised body to be drawn live.
There is no retained picture of Balloons. This uses the existing
rail target and the same resolution, shaders and letter meshes.

| Build and input | Seconds | Flips | Flips/s |
| --- | ---: | ---: | ---: |
| 39e17df16, windowed after leaving fullscreen | 10.015 | 200 | 19.97 |
| Same head with live body | 12.017 | 721 | 60.00 |
| Same change, 60 injected taps | 30.024 | 1,803 | 60.05 |
| Same change, title drag | 12.009 | 721 | 60.04 |
| 440a0365d with live body, repeat | 12.016 | 721 | 60.00 |
| Repeat, 60 injected taps | 30.014 | 1,802 | 60.04 |
| Repeat, title drag | 12.009 | 721 | 60.04 |

Send a tap every half second at x = 784, 970, 1156 in rotation and
y = 220, 315, 410, 505, advancing the height every three taps.
Some taps miss. For the drag, press the title at (968, 16), move
22 pixels left and hold for half a second. Move left and back over
60 pixels every two seconds with 60 touch moves per second. Return
to the original position and release after timing.

There were no framebuffer readbacks during the timed runs. The last
256 intervals of the repeat without input had a 16.656 ms median,
16.664 ms p99 and 16.665 ms maximum. These are presentation intervals.
They do not measure input latency or count distinct app updates.

## Visual checks

Compare paired Pi screenshots outside the timed runs, in the debug
client's 8-bit SDR output. All 475,200 pixels in the left 660 columns
matched the baseline on both builds. Outside those columns and the
animated window at (688, 32), 1,220 of 79,040 pixels differed by
at most one channel step. In separate pop checks, sample saturated
gold pixels every four pixels in the middle lane, tap a stroke and
sample again after 220 ms. Counts fell from 707 to 33 and from 701
to 31 on the two builds.

On the final build, sample every fourth row of Home and the app in
separate rectangles before and after wheel input at (211, 445). At
rest no Home samples changed while the canvas kept moving. Scrolling
changed 4,648 Home samples. After scrolling back and returning touch
to Balloons, all 475,200 pixels in the left 660 columns again matched
the initial image. The 60 Hz runs cover a stationary neighbor and
dragging the live window, excluding scrolling and capture.
