# 2027-01-01, Pi 5, independent loader

G4 standalone recovery and M7 acceptance 10. Compare the Linux selector
with the [independent loader](../../host/pi5/loader/README.md) using
the same editable pair. Keep the retained foundation, automatic reset,
SD ticket, watchdog and independent presentation observer.

## Setup

Physical Raspberry Pi 5, 8 GiB, Active Cooler, microSD, Touch Display 2
at 1280 × 720. Garden Linux 7.3.10, 4 KiB pages, native EL0 without
nesting. M5 MacBook, Debug Probe, paired Ethernet and Openterface.
Use the [corrected V3D driver](pi5-cold-shader.md) in the preferred
bank and stock Mesa in the retained one. Build from f462be70b with
isolated installation paths. Prepare the same editable seed for both
banks, root `44d3dd00056d`, manifest `07b6ea5d4a4b`, retained A
`413eb3770d94`, preferred B `8e24695a4283`. Keep the original pair and
its store separate.

Align host UART arrival times and the first USB Alt-Space write to
each boot's firmware `Starting OS` timer. Check Skyview over Ethernet
and return to Home with Escape. The third flip bounds the first visible
response. The timer excludes any interval before the firmware clock
starts. These are individual observations, not a latency distribution.

## Warm comparison

One Pi OS tryboot per path. The control ran first. The loader run
followed the verification experiments below.

| Milestone | Linux selector | Independent loader |
|---|---:|---:|
| Firmware handoff | 6.376 s | 7.006 s |
| First kernel or loader | 6.423 s | 7.046 s |
| Garden Linux | 7.695 s | 7.095 s |
| Touchscreen | 9.137 s | 8.332 s |
| First flip | 10.381 s | 9.594 s |
| Second flip | 10.514 s | 9.710 s |
| B confirmed | 10.532 s | 9.733 s |
| Alt-Space sent | 10.554 s | 9.769 s |
| Third flip | 10.581 s | 9.794 s |

The two Linux banners were 1.272 s apart on the control. The loader
started at 7.046 s, matched the ticket at 7.057 s and finished verifying
at 7.083 s. The firmware now reads the 19,919,028-byte bundle and took
630 ms longer to hand off. Garden Linux started 600 ms earlier. The
remaining 187 ms of the 787 ms response difference came after the
Linux banner. Do not attribute that whole difference to selection.

An initial read-only check took 5.085 s from ticket match to hash
completion with caches off. Caching just the payload left 3.959 s
including the ticket write. Caching the constants and stack too brought
the same interval to 26 ms. The successful warm boots rearmed B after
the second flip. Both Home and Skyview PNGs matched the control.

## Recovery

Change one byte at offset 12,345 in the staged bundle only. The loader
matched the ticket, cleared it, logged a changed image and reset without
entering B. Firmware started A, which reached Home and responded to
Alt-Space. Return to Raspberry Pi OS and check all 4096 ticket bytes
are zero. Restore the intact bundle without rearming.

After a clean halt, remove USB-C power for ten seconds. The first
boot reported `power-on-reset 1`. The loader chose the retained path at
6.998 s. After one automatic restart, the A identity appeared and the
first shortcut response arrived at 17.191 s from the initial firmware
timer. Both screenshots matched the control. This checks persistence
across power loss with a spent ticket. It does not interrupt a card
write or exercise journal replay.

## Timed cold start

Rearm the disposable ticket from Pi OS, verify the same two routes,
halt and disconnect USB-C for ten seconds again. Confirm
`power-on-reset 1`. One cold start with the intact bundle gave the
following times.

| Milestone | Elapsed |
|---|---:|
| First BOOTSYS message | 1.128 s |
| Bootloader | 4.330 s |
| Firmware handoff | 7.206 s |
| Loader started | 7.245 s |
| Ticket matched | 7.255 s |
| Bundle verified | 7.282 s |
| Garden Linux | 7.290 s |
| Touchscreen | 8.527 s |
| Init started G root | 8.888 s |
| Home startup message | 9.047 s |
| First Home presentation | 9.813 s |
| Second presentation | 9.963 s |
| B confirmed | 9.990 s |
| Sent Alt-Space | 10.007 s |
| First visible response | **10.030 s** |

The earlier [two-kernel cold start](pi5-cold-shader.md) reached the
same response at 10.457 s. The observed difference is 427 ms. The
earlier boot had a different pair and reached firmware handoff 895 ms
sooner. There is only one timed cold run per configuration.

The remaining 2.030 s gap to 8 s is much larger than the 37 ms the
loader spent checking the ticket and image. Separate the cost of
reading the bundle from other firmware work before changing the
format. The other substantial intervals are 1.204 s from Linux to
the shared desktop and 1.319 s from there to the first flip.

The cold Home and Skyview screenshots matched the control byte for byte.
After returning to Pi OS, the ticket again held the preferred identity.

## Touch and restoration

On a separate warm boot of B, press both top corners at the logo.
The physical panel triggered the menu. Tapping **Start Raspberry Pi OS**
reached Pi OS over the existing recovery route and left the test ticket
empty. Compare the original installation's store and private key on the
board before returning to normal boot. Both matched. Restore and verify
the original configuration, tryboot and Pi OS files and remove the test
profile and banks. The normal selector confirmed original B
`d5c007bf9ef8`. No EEPROM or partition changes.
