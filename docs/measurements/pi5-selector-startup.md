# 2026-12-27, Pi 5 selector, time to interactive Home

G4 foundation rollback and M7 acceptance 10. On the
[shared installation](pi5-cold-rollback.md), how much time does the
selector add before Garden's kernel starts? Can the matching desktop
respond to a keyboard shortcut after a protected boot?

## Hardware and method

Physical 8 GiB Pi 5, microSD, Active Cooler, Touch Display 2, USB/HDMI
Openterface, Ethernet and Debug Probe. Original EEPROM settings, firmware
086b83e3. Linux 7.3.10, 4 KiB pages, native EL0 cells, no nesting.
Run B with native Dawn GLES on V3D. Keep the existing confirmed A,
B and shared desktop. Time 115200-baud UART blocks on the M5 Max Mac
(macOS 27.2, 16 KiB pages). For each restart, start at the Pi OS
restart line. On KMS frame two, send Alt-Space through the KVM and
time the third presentation. Check Skyview and Home via the paired
bridge. This measures a response, with USB, UART and display timing
uncertainty. It does not measure first light or the earliest possible
key delivery.

Use a separate ext4 attempt record for instrumented one-shot trials.
Time the code around each asset read with CLOCK_MONOTONIC and check
the full image identity. The uninstrumented trial uses the real record,
the same kernel and the built archive without diagnostic prints.
Compare the selector interval between the two Linux banners.

| Pi OS restart, one boot each | Firmware handoff | Selector interval | First KMS | Third KMS |
|---|---:|---:|---:|---:|
| 64 KiB reads, full RAM | 7.146 s | 4.163 s | 14.954 s | 15.188 s |
| 64 KiB reads, 512 MiB | 7.069 s | 3.865 s | 14.561 s | 14.811 s |
| 1 MiB reads, 1 GiB | 7.082 s | 1.239 s | 11.993 s | 12.226 s |
| Also request performance governor | 7.074 s | 1.239 s | 11.919 s | 12.219 s |
| Uninstrumented trial, default governor | 7.078 s | 1.240 s | 11.937 s | 12.186 s |
| Installed, ordinary restart | 7.083 s | 1.239 s | 11.850 s | 12.084 s |

Reading and hashing the 7.4 MB kernel and reading, hashing and copying
the 10.9 MB archive took 1.275 and 1.898 s with 64 KiB requests.
With 1 MiB requests these steps took 0.221 and 0.327 s. The record
write and verification took about 1 ms on both. Keep the flush before
handoff. A separate diagnostic tried file access hints, but the tiny
kernel has no advice syscalls. No hints or governor override ship.

Limit only the selector to 1 GiB. The kernel handoff uses a fresh
command line. Garden reported the same 7792 MiB initial cell budget
in both cases. Home and Skyview captures each matched the original
pixels. The paired bridge reported the watchdog active. The production
trial returned to Pi OS with marker 74. After installation, an ordinary
restart reached B and returned to Pi OS with marker 73. The checksums
of `config.txt`, `tryboot.txt` and the saved Pi OS configuration matched
their pre-installation values.

The firmware first read the one-shot configuration about 5.25 s into
the uninstrumented restart. The five-second target is already past at
that point. The final Garden kernel still needs about 3.8 s to the
keyboard response. A retained boot still uses a second firmware pass
so a further reset can reach Pi OS directly.

## Physical cold start

After a clean shutdown, disconnect USB-C power for ten seconds and
reconnect once. The probe recorded `power-on-reset 1`. For this one
run, anchor UART arrivals to the firmware's `Starting OS 6918 ms`.
The estimates below exclude any delay between plugging in the cable
and the firmware clock starting. The restart table uses a different
origin.

| Event | From firmware timer start |
|---|---:|
| First BOOTSYS line | 1.015 s |
| Read config.txt | 5.093 s |
| Firmware handoff | 6.918 s |
| Selector Linux banner | 6.965 s |
| Garden B Linux banner | 8.208 s |
| Multitouch detected | 9.578 s |
| First Home presentation | 11.677 s |
| Second presentation | 11.809 s |
| Host sends Alt-Space | 11.818 s |
| Selector confirms B | 11.833 s |
| Third presentation, Skyview | 11.943 s |

The cold selector interval was 1.243 s. Garden then needed 3.735 s to
the shortcut response. Skyview and Home after Escape matched the
baseline captures byte for byte. Ethernet reported an active watchdog
and a matching boot logo. Even eliminating the selector interval would
leave about 10.7 s with these firmware and Garden timings.
