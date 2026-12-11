# 2026-12-11, native initramfs, size and boot time

The Mac boot images use `zstd --fast=8`. The comparison uses Garden
`5b737d03` and Virtualization.framework with four vCPUs, 2 GiB of RAM,
4 KiB guest pages and no nested virtualization. Both Linux 7.3.3 kernels
were built with Homebrew Clang and LLD 23.1.5. The compressed build adds
`CONFIG_RD_ZSTD=y` and uses zstd 1.5.7. The cpio files have the same entries
and payloads. Archive timestamps vary between builds.

## Image size

| File | Uncompressed cpio build | zstd build |
|---|---:|---:|
| Development initramfs | 125,949,440 bytes | 88,186,034 bytes |
| Kernel `Image` | 4,913,160 bytes | 4,978,696 bytes |
| Development initramfs plus kernel | 130,862,600 bytes | 93,164,730 bytes |
| Standalone loader | 39,878,656 bytes | 30,169,155 bytes |

The installed loader is 9.26 MiB smaller. Using the release `ditto` ZIP
options, its individual ZIP entry grows from 20,262,334 to 20,706,540 bytes.

## Boot time

Each headless run used an APFS clone of the same store and booted
`/tests/hello.bin` from the initramfs without a share. The kernel time is its
timestamp on `Run /init`. The host time is from spawning `vzrun` to reading
`hello from cell` on its console. Every measured boot printed the synchronous
and batched NOP timings and the cell exited 0.

Figures are medians and ranges. Runs alternate the starting variant each
round. The compiler-enabled runs use the same guest gateway, source and init
binaries. Each runner has a manifest for its exact kernel and archive, so the
host copies and hashes each image before the VM starts.

### M1 Max

The final build ran on `mbm1.local`, an M1 Max (MacBookPro18,4) on macOS
27.0 (26A428) with 16 KiB host pages. The one-minute load average was 2.79
at the start and 3.00 at the end. One warm-up boot per variant precedes
each series.

| Milestone | Uncompressed | zstd `--fast=8` |
|---|---:|---:|
| Kernel entry to `/init`, 9 boots each | 48.1 ms (47.6–49.3) | 92.6 ms (91.9–93.9) |
| Runner launch to Hello, same boots | 227.0 ms (224.4–230.2) | 265.6 ms (263.8–269.8) |
| Runner launch to source graph ready, 7 compiler-enabled boots each | 357.7 ms (356.5–365.4) | 368.6 ms (367.5–371.5) |

### M5 Max

The first comparison ran on the heavily loaded local M5 Max (Mac17,7),
macOS 27.2 (26B123), with 16 KiB host pages.

| Milestone | Uncompressed | zstd `--fast=8` |
|---|---:|---:|
| Kernel entry to `/init`, 5 boots each | 34.6 ms (33.6–35.2) | 67.5 ms (67.2–68.2) |
| Runner launch to Hello, same boots | 190.7 ms (184.1–196.8) | 220.3 ms (217.1–228.2) |
| Runner launch to source graph ready, 7 compiler-enabled boots each | 293.4 ms (287.4–309.2) | 302.5 ms (294.0–319.1) |

One warm-up boot per variant precedes the compiler-enabled readings.

The initial comparison at zstd level 3 used nine boots per variant after
warm-up. It reduced the development initramfs to 50,532,504 bytes. Boot to
Hello took 296.9 ms (284.8–314.0), up from 208.8 ms (188.5–234.5) in that
series. `--fast=20` shortened the headless time to 212.5 ms (209.6–217.7) in
the five-boot series and kept 99,265,005 bytes of the development initramfs.
