# 2026-12-26, Pi 5 paint pipeline creation

These trials used the #825 tree with the native encoder limit raised
for Home, before the new Home in #812 and the compiler fix in #832.

M7 acceptance 10. Preserve the 1280 × 720 compositor output while
measuring time to first presentation. Use the [blend startup
procedure](pi5-blend-startup.md) with the [two-read panel
probe](pi5-panel-probe.md). Raspberry Pi 5, 8 GiB, Active Cooler,
Touch Display 2, SD, Linux 7.3.10-garden-pi5, 4 KiB pages, native
EL0, no nesting. Native Dawn GLES on V3D 7.1.7.0, Mesa 26.2.8.
MacBook Pro M5 Max, macOS 27.2, 16 KiB pages. One 115200 baud
Debug Probe reader across reboots, paired Ethernet for input and
capture. Each shader version uses its own installed development store.

The control passes a constant paint kind to a shared
WGSL function. Split the image, outline and box entry points so each
reaches only the code it uses. The first split clipped the blurred
and regular box results in separate branches. The final version
chooses the color first and clips once.

## Native calls through first present

One traced boot per version. Milliseconds. The first three columns
are included in the pipeline total. Submission may include work
deferred by the driver. Home and the GPU service run concurrently.

| Shader | Image | Outline | Box | All pipelines | Submissions | Home log to flip |
|---|---:|---:|---:|---:|---:|---:|
| Shared | 117.7 | 131.7 | 120.0 | 584.2 | 426.3 | 1207 |
| Split, two clip sites | 80.7 | 104.2 | 97.4 | 506.5 | 509.9 | 1282 |
| Split, one clip site | 78.3 | 103.4 | 78.1 | 478.6 | 404.0 | 1169 |

The first split spent the pipeline saving in submissions. With one
clip site, pipeline creation took 106 ms less than the control (18%).
The three Home, Skyview and returned Home captures matched byte for
byte across the traced boots.

Most of the saving overlapped other startup work. The wire request
creating the first five pipelines fell from 471 to 365 ms. After
configuration the gap to the next wire request grew from 132 to
233 ms. From the start of that five-pipeline request to the first
submission took 631 ms on the control and 630 ms on the final split.
The service finished preparing earlier and waited for work.

## Normal GPU service

Boot from Raspberry Pi OS using one-shot trials. Read seconds from
the host timestamp of the restart message. A flip can be a clear.
The captures follow Ethernet reconnection, so these timings do
not establish when Home was first visible or interactive.

| Shader | Panel retry | Linux | Home log | Flip 1 | Flip 2 | Home to flip 1 |
|---|---|---:|---:|---:|---:|---:|
| Shared | No | 7.182 | 8.746 | 9.917 | 10.033 | 1.171 |
| Split, two clip sites | Yes | 7.112 | 8.709 | 10.001 | 10.134 | 1.292 |
| Split, one clip site | Yes | 7.186 | 8.780 | 9.971 | 10.121 | 1.191 |
| Split, one clip site | Yes | 7.208 | 8.786 | 9.952 | 10.068 | 1.166 |
| Shared | Yes | 7.098 | 8.701 | 9.879 | 9.995 | 1.178 |

Linux to first flip took 2.735 and 2.781 s on the control and
2.785 and 2.744 s on the final split. These two runs per version
show no consistent improvement to first presentation.

Both final boots matched the second control in all three PNGs.
On the first control, Ethernet came up later and the clock in
Skyview advanced one minute. All 101 differing pixels fell inside
the changed digit. The Goodix multitouch device registered on all
eight boots with the two-read kernel, six via the post-display
probe. View changes used paired input. No physical taps were tested.

In a separate Mac Garden VM, the aligned and filtered group paths
matched in all 17 non-normal modes in every binary16 channel.
Forcing compact coverage in the full-coverage scene scopes test
still fails its rounded-corner check. The control and both splits
gave the same red value of 0.20752 there. The full-coverage test
expects about 0.215.
