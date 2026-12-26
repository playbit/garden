# 2026-12-25, restarting an installed desktop without restarting Linux

Raspberry Pi 5, 8 GiB, Active Cooler, Touch Display 2, SD, native
EL0 on Linux 7.3.10-garden-pi5, 4 KiB pages, no nesting. The Mac
recorded UART from the Debug Probe at 115200. The paired KMS build
used Mesa 26.2.8. For these tests only the development directory
in the SD opener was changed to a fresh private directory. The
Mac seeded each test profile with that exact Bedrock.

Start the Mac monotonic timer before sending the Openterface F12
press, hold it for 100 ms, then press F9. Read the timestamps of
the following lines on UART. On the first KMS acknowledgement send
Alt-Space and check Skyview over Ethernet. Press Escape and check
Home. Times include KVM and serial delay, in seconds.

| Selected desktop | Restart message | Home log | First KMS | Second KMS |
|---|---:|---:|---:|---:|
| Original | 0.261 | 1.309 | 3.029 | 3.197 |
| Original | 0.342 | 1.375 | 3.126 | 3.286 |
| Edited | 0.307 | 1.287 | 3.053 | 3.191 |

The first frame took **3.05 s** at the median. The two-second goal
remains open. The comparable one-shot boot from Pi OS on the same
build took 11.36 s from the kernel restart message. The timers
start at different events. Neither measures a cold power-on.

All three times the Ethernet operator returned, Linux uptime kept
advancing, Goodix was detected and Skyview responded. The first
restart reproduced all 921,600 RGB pixels of the previous Home.
For the edit, change sys.home.frame.BAR from 24 to 36 in Home,
commit, request This instance, prepare and select using the physical
keyboard. The new root was confirmed at 3.19 s and Home's title
moved from y=8 to y=14. The next paired reboot returned to Pi OS.

## Host control

MacBook Pro M5 Max, macOS 27.2, 16 KiB host pages. One headless
Garden VM on Linux 7.3.3 with 4 KiB pages and EL0 cells, no nested VM.
Run `background=1 ./run.sh incognito=1 _build/tests/hello.bin`.
Before and after service teardown, one run each, synchronous NOP
1,931 and 1,334 ns, batched 10 and 7 ns. Both exited zero. These
are controls on a busy build host, with no inference of IPC speedup.
