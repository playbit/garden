# 2027-01-01, Pi 5, compress the kernel before the firmware reads it

G4 standalone recovery and M7 acceptance 10. The [one-kernel loader](pi5-loader.md)
moved the preferred bank read onto the firmware path. Measure the time
between the firmware's loading and loaded messages for the bundle. Count
the cost of expanding and verifying it before judging the result.

Use a physical Pi 5, 8 GiB, Active Cooler, microSD, 1280 × 720 Touch
Display 2, Linux 7.3.10 with 4 KiB pages, native EL0, no nesting. M5 Mac
with the Debug Probe, paired Ethernet and Openterface. The clock starts
at firmware timer zero, which may lag physical power application. Align
UART arrivals and the host's Alt-Space write using each boot's Starting OS
message. Send the shortcut after the second flip. Check Skyview, send
Escape and check Home.

Prepare an isolated editable pair at 19abebfd0 with the same V3D worker
patch as in the previous run, root `417557c20d7a`, manifest
`fab3e8d54f24`, retained A `3710ee0d5fc7`, preferred B `d708b29f119c`.
Use the same B for all trials. The treatment changes the loader and
the representation in its bundle. Both banks stay intact. Keep the
preallocated ticket, watchdog and second-flip confirmation.

## Warm trials

Pi OS tryboots in run order. All entries in ms. Read and check are
durations. Check runs from ticket match through clearance and verification,
including decompression where applicable. Other columns use firmware
timer zero.

| Bundle | Read | Firmware handoff | Check | Garden Linux | First flip | Host key | Third flip |
|---|---:|---:|---:|---:|---:|---:|---:|
| Original 1 | 880 | 7047 | 26 | 7131 | 9663 | 9843 | 9862 |
| LZ4 1 | 702 | 6813 | 50 | 6920 | 9434 | 9619 | 9650 |
| Original 2 | 881 | 6977 | 27 | 7061 | 9557 | 9757 | 9790 |
| LZ4 2 | 705 | 6824 | 50 | 6929 | 9402 | 9590 | 9618 |

The 7,424,008-byte Image compresses to 3,673,443 bytes on the Mac
with LZ4 HC at level 12. The firmware bundle goes from 19,915,988 to
15,856,852 bytes including alignment. The archive is already Zstandard
compressed and stays in place. The loader checks the entire packed
bundle and the expanded Image.

The read saved 176–178 ms. Checking cost 23–24 ms more, leaving a net
153–154 ms across those two steps. The shortcut arrived on screen
172–212 ms earlier in the two pairs. The additional difference includes
variation elsewhere in the boot. The 691–701 ms from bundle loaded to
firmware handoff barely changed. Both screenshots matched byte for byte
across the four runs. The observer rearmed B each time.

## Physical cold start

Rebuild the loader and pack the same B again. Require the loader binary
and all staged files to match the warm run byte for byte. Verify the
ticket, retained route and Pi OS escape. Halt, disconnect only USB-C for
ten seconds and reconnect. The probe reported `power-on-reset 1`.

| Event | Elapsed |
|---|---:|
| First BOOTSYS | 1.016 s |
| Bootloader | 4.207 s |
| Firmware handoff | 6.752 s |
| Loader start | 6.790 s |
| Ticket matched | 6.801 s |
| Expanded kernel verified | 6.851 s |
| Garden Linux | 6.859 s |
| Bedrock opened shared desktop | 8.009 s |
| Touchscreen | 8.037 s |
| Init started G root | 8.409 s |
| First Home presentation | 9.320 s |
| Second presentation | 9.470 s |
| B confirmed | 9.479 s |
| Sent Alt-Space | 9.508 s |
| First visible response | **9.537 s** |

The bundle read took 700 ms. Verification including clearance and
expansion took 50 ms. The cold Home and Skyview PNGs matched the warm
controls. This run was 493 ms quicker than the earlier 10.030 s cold
observation. Those runs used different roots and the bootloader alone
started 123 ms earlier this time. Use the alternating comparisons above
to estimate the effect of compression. These are individual runs.

After the trial, the original boot configuration, tryboot configuration
and Raspberry Pi OS recovery files matched their pre-test hashes.
The temporary files were removed. The original selector confirmed bank
B `d5c007bf9ef8` and Home showed My Garden again.

The 8 s target is still 1.537 s away. Even removing all 700 ms of the
remaining bundle read would leave 837 ms to find. The next large
intervals after firmware are Linux to the shared desktop (1.150 s)
and the shared desktop to the first flip (1.311 s). Measure how much
can overlap before changing the recovery or display paths.
