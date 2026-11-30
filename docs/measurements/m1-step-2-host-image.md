# 2026-11-06, M1 step 2, the Garden host image on the Mac

Booted the Garden kernel and initramfs under Virtualization.framework. The only
process, `sv` as `/init`, printed one line and powered off. Targets were an
`Image` under 6 MiB and kernel-to-`sv` time under one second.

| Item | Value |
|---|---|
| Machine | Apple M5 Max, macOS 27.2; `_build/vzrun` (Virtualization.framework, `VZLinuxBootLoader`, nested virtualization on), 4 vCPUs, 1 GiB |
| Kernel | Linux 7.3.3 (the stable release of that day), pristine, `tinyconfig` + `linux/garden.config`, **4 KiB pages**, built on the Mac by `linux/build.sh` with Homebrew clang 22 and lld 22 |
| Configuration | 486 options set in `.config`, 431 of them `=y` |
| `Image` | 3,913,736 bytes (3.73 MiB), uncompressed |
| Command line | `console=hvc0` |
| Code | M1 step 2 as of `d1fec27`, the commit that added this entry |

| Run | kernel to `Run /init` (kernel clock) | `vzrun` start to exit 0 (wall) |
|---|---|---|
| 1 | 16.99 ms | 0.13 s |
| 2 | 16.64 ms | 0.11 s |
| 3 | 16.87 ms | 0.12 s |

Kernel time starts at kernel entry. Wall time includes VM creation, console
output and power-off. The kernel used untuned `tinyconfig` with `-Os`.

The first visible console line (`clk: Disabling unused clocks`) appeared around
16 ms because the virtio backlog replay preceded port registration. The
synchronous `sv` line arrived on every run. The kernel's later power-down line
was lost even with a 200 ms runner grace period.

`linux/build.sh` from a clean tree (after `make mrproper`, tarball present)
takes 21 s wall on this machine; a second run with nothing changed takes
1.8 s and rebuilds nothing.
