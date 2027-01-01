# 2027-01-01, Pi 5, cold start with the corrected V3D workers

G4 standalone recovery and M7 acceptance 10. One physical cold boot
reached Home at **10.275 s** and showed the first response to Alt-Space
at **10.457 s**, 2.457 s over the 8 s goal. These times start at the
firmware timer. They exclude any delay from reconnecting power until
that timer starts.

## Setup

Raspberry Pi 5, 8 GiB, Active Cooler, microSD, 1280 × 720 Touch Display 2,
Linux 7.3.10, 4 KiB pages, native EL0 without nesting. The M5 Max Mac
ran macOS 27.3.1 with 16 KiB pages. Use the [earlier GLES setup](pi5-shader-overlap.md)
on ae9ea0730 with the untraced Mesa 26.2.8 driver from the patch at
7508eaa2c. This includes the acquire fence after waiting for worker
completion. The patched source matched the cross-compiled source.

Prepare both selections on a fresh copy of the same editable seed
(root `44d3dd00056d`, manifest `07b6ea5d4a4b`). Keep the original
installation separate. Retain stock A (`72f08dce4158`) and select
experimental B (`a7f643e4f2a0`). Keep image verification, two kernels,
the ticket flush, watchdog and touch recovery. The setup boot used the
earlier driver and is excluded.

## Physical cold start

After the probe reported power down and halt, disconnect only USB-C
power for ten seconds and reconnect once. Confirm `power-on-reset 1`.
Align Debug Probe arrivals and the host USB keyboard write to the
firmware's `Starting OS 6311 ms` on the same host clock.

| Event | Elapsed |
|---|---:|
| First BOOTSYS message | 1.016 s |
| Bootloader | 4.202 s |
| Firmware handoff | 6.311 s |
| Selector Linux banner | 6.358 s |
| Garden Linux banner | 7.630 s |
| Touchscreen detected | 9.010 s |
| Init started the G root | 9.334 s |
| Home startup message | 9.492 s |
| First Home presentation | 10.275 s |
| Second presentation | 10.391 s |
| Selector confirmed B | 10.404 s |
| Host sent Alt-Space | 10.426 s |
| Third presentation | 10.457 s |

The third flip came 31 ms after the host write. This bounds the visible
response including USB and serial timing. The Ethernet bridge showed
Skyview twice and Home after Escape. Both PNGs matched the stock warm
control byte for byte. The watchdog was active and the logo matched.
The GPU service reported zero copies and no GPU fault or validation
error appeared. Service readiness to first flip took 1,236 ms
(1,055 to 2,291 ms on Linux's monotonic clock).

The [earlier protected cold boot](pi5-protected-home.md#physical-cold-start)
responded at 10.771 s. The difference of 314 ms between single samples
on different builds cannot isolate the driver effect. The interval
between kernel banners took 1.272 s on this run. At the Garden Linux
banner only 370 ms remained in the 8 s budget.

## Restoration

Return through Raspberry Pi OS. Verify the original boot files and
Pi OS recovery against their saved checksums, both installed banks,
the selector, the original B ticket and the on-board store and key
digests. Remove the isolated test files. A normal restart confirmed
the original B (`d5c007bf9ef8`) with two presentations, the original
Home title at y=12 and the watchdog active.
