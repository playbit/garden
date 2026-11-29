# 2026-11-29, the web host on unkernel df6d726: tests/hello in a browser tab on the kernel before and after

The web host's kernel is unkernel's (docs/web.md), built at a pinned
commit with Garden's shmem hook and `host/web/esr.patch`
(host/web/setup.sh, host/web/build.sh). The pin moved from 30d35d0 to
df6d726, unkernel's release v0.2.0-261128, 28 commits on. The kernel
under `sv` and the cells changed with it, and the SDK the page loads:
`get_user()` and `put_user()` of an aligned word became one load or
store where they were a `memcpy`, the kernel's configuration gained
netfilter and bridging for Docker, and its patch series was folded.
The CPU emulator did not change. This entry has `tests/hello` in a tab
on the two kernels.

## Method

Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages. A headless
Chromium 149 (the headless shell), the kernel and the cell on one
thread of the tab, one CPU, 2,048 MiB. Garden is main at aa532ad9 for
both: `sv`, the launcher, `hello` built for the web target, and the
page. Only the kernel and the SDK differ, each built by
`host/web/build.sh` in the same VM with the same compiler. One sitting,
16 pairs in two sets of 8, the order of each pair by a coin, a new
browser for every run.

The Mac was busy, a load average of 8 to 17: other sessions built and
measured, and a review of another change ran beside the second set.

The guest's counter in a tab counts instructions and not time
(docs/measurements/web-host.md), so the figures are the ones `hello`
prints from `sv`'s two `CLOCK` calls, the browser host's clock.

## What it read

A synchronous round trip, µs:

| Set | 30d35d0: median, range | df6d726: median, range | df6d726 less 30d35d0, by pair |
|---|---|---|---|
| 1 | 10.12, 9.32 to 11.48 | 10.08, 9.07 to 10.47 | median -0.25, 6 below zero and 2 above |
| 2 | 10.29, 8.89 to 11.32 | 9.16, 8.97 to 10.57 | median -0.36, 7 below and 1 above |
| both | 10.12, mean 10.19 | 9.78, mean 9.71 | median -0.36, mean -0.48, 13 below and 3 above |

A batched op, ns: medians 122.5 and 122.5 over the 16 pairs (109 to 169
on 30d35d0, 108 to 140 on df6d726), 9 pairs below zero, 6 above and one
at it.

The kernel: `vmlinux32.wasm` is 8,288,681 bytes at 30d35d0 and
8,772,670 at df6d726, 484 KB more; 2,734,741 and 2,904,794 through
`gzip -9`, 170 KB more.

## What to take from it

A round trip is a system call into the kernel, and reads about 0.4 µs
less on the newer one, 13 pairs of 16 one way. That fits the change to
`get_user()` and `put_user()`, the one of the 28 commits found on a
system call's path; the cause was not isolated. A
batched op is emulated user code, the emulator is the same, and the
pairs do not tell the two kernels apart there.

Both arms read higher than the three runs of
docs/measurements/web-host.md (8.82 to 9.53 µs on 30d35d0): the Mac was
busier in this sitting, which is why the comparison is by pair.

## Not measured

The page's time to its first `sv` line, which the larger kernel could
move: six single runs on each read 66 to 85 ms on 30d35d0 and 69 to 74
on df6d726, not in pairs. The GPU ring's round trip, by a clock that is time. A
quiet Mac. A visible browser window, Safari and Firefox.
