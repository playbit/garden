# 2026-11-07, M4 step 1, the display device and first light

[M3 setup](m3-step-1-host-threads.md) plus DRM and virtio-gpu. With
`run.sh display=1`, `vzrun` opened a window on one 1280 × 800 scanout. The
supervisor opened `/dev/dri/card0`, selected the preferred mode, mapped two
dumb buffers at 2 MiB-aligned addresses, filled the first and set the CRTC.
Timed `run.sh` launch to `vzrun` exit on the Mac, booting only `apps/wait`,
which exited immediately.

| Run | Result |
|---|---|
| `sv`'s display lines | `1280x800 at 60 Hz, connector 41, crtc 40`; `two buffers of pitch 5120, the first frame is on screen` |
| the boot without the device | 0.203, 0.224 and 0.218 s |
| the boot with the device and the window | 0.377, 0.376 and 0.385 s |
| `apps/hello` with the display up | 31,003 ns per sync round trip, 33 ns batched, 1,001,035 exits |
| the window | a gradient, green along x and blue along y, 1280 × 800 points at the Mac's scale |

The device and the window together cost the boot about 160 ms, far
more than the 8.5 ms a virtio device cost in M2, and the guest's share
is small: the kernel's timestamps put the driver's probe at 51 ms and
`init` at 53 ms, a millisecond for virtio-gpu, so the rest is the Mac's
side, the application, its window and the scanout, which this step does
not split further. The kernel grew from 4,188,168 to 4,651,016 bytes for
DRM. `sv` is 51,208 bytes. Nothing on the ring path changed.

The same day the modeset became atomic and `sv`'s main thread an `epoll`
loop at `SCHED_FIFO`'s highest priority, the flush tick a timerfd and the
POSIX timer gone from the kernel (docs/m4.md 2, decisions 8, 9 and 16).
The display line gained the plane, `plane 35`; `apps/space`'s flush came
13.6 ms after a commit at the wait and 23.2 ms at the tick, as before;
`apps/hello` with the display up 30,133 ns per sync round trip;
`apps/ping` with `apps/pong` 103,714 ns per round trip. `sv` is 56,016
bytes and the kernel 4,585,480.
