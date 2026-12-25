# 2026-12-25, native G on Raspberry Pi 5, full Home build time

On the 8 GiB Raspberry Pi 5 with Active Cooler, 7-inch
Touch Display 2 and SD storage, an edited `sys.home.session` took
**3.95 s** at the median in the native G compiler. The median from
Prepare to the next review page was **8.79 s**. All three changes
booted on this board and reached the confirmed slot.

## Method

Use the [editable Pi installation](../running.md#edit-and-restart-the-pi-desktop-locally).
The measurements used the development image with paired control,
Linux 7.3.10-garden-pi5 (4 KiB pages), EL0, no nesting. The initial
bootstrap ran on an M5 Max with macOS 27.2, 16 KiB pages and a 4 GiB
Garden VM. The Pi built each change itself. The Mac sent input through
the paired channel and an Openterface USB keyboard, recorded UART from
the Debug Probe and checked the rebooted display.

Start from 24 in `sys.home.frame.BAR`. Change the value to 36, 32 and 28
in turn. Commit and request this instance, prepare, select, restart and
check Home after each change. Each trial built two new program hashes,
first `sys.garden.main` and then `sys.home.session`. The entire Home
program was recompiled and linked each time. Unchanged companion
programs were already present. No Linux worker build occurred.

## Results

The G child reads its monotonic clock before unpacking the source and
after parsing, checking, emitting code and linking. The check interval
includes resolution, digest computation and setup for emission. The
last interval includes output allocation. Times below are milliseconds.
Home produced 2,301,552 bytes each time.

| BAR | Parse | Check | Code | Link | Home | Root | Prepare to review |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 36 | 312 | 1,264 | 2,357 | 12 | 3,945 | 1,747 | 8,736 |
| 32 | 305 | 1,262 | 2,371 | 12 | 3,949 | 1,750 | 8,793 |
| 28 | 308 | 1,278 | 2,396 | 12 | 3,994 | 1,747 | 8,794 |

The last column uses receipt of the two operator lines on UART,
sampled at about 10 ms. It excludes user input time and reboot. About
3.06 s at the median fell outside the two G timers. That includes
Source and init work, job setup, publication and presenting the review.
The trace does not isolate their individual costs.

These runs used the instrumented qualification reader on `a8e7e5de2`,
toolchain `3c179dfcb99fd8f9538c6f95b700fba5c728d6e25eeb891b68b19e7cece765fe`.
The native compiler and support objects were embedded in Source. The
initial 2 GiB Mac bootstrap exhausted Source's memory share while
expanding the root program. The 4 GiB bootstrap completed nine builds.
The earlier LLVM profile took about 379 seconds to prepare the change
from 24 to 36, including 371 seconds compiling and linking Home. This
is a historical single run with a different compiler and image.

## Integrated build check

A clean development profile built with `gmake pi5-kms PI5_STORE=installed
PI5_DEBUG=1` used toolchain
`5b92dbb1b368c08fe925cdedbe8fba57a11e2c92edb7502a3f8172023c960ec0`.
Its packaged grant service uses the ordinary 120 second budget and
an empty worker object list. Returning to the regular Mac build and
then rebuilding for the Pi reproduced Source, the SDK, grants and
compiler manifest byte for byte.

Repeat 24 to 36 on the physical board. The root took 1,743 ms, Home
3,940 ms (307 parse, 1,254 check, 2,368 code, 12 link, independently
rounded). The two review lines were 8,785 ms apart, including closing
and reopening review with F12 during the build. The Pi confirmed
`bfa930eaa1d0948deda7477ca28a3654edaded6bdfa1a1a40949e0fbcfe1003d`
as good after restart.
