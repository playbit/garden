# 2026-11-06, M1 step 2, the Garden host image on the Mac

The first boot of our own kernel and initramfs under Virtualization.framework
(docs/m1.md section 1). No cell runs yet: `sv` is `/init`, prints one line
and powers off. The targets in docs/m1.md 1.1 were `Image` under 6 MiB and
kernel boot to `sv` under one second.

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

The kernel clock starts when the kernel does; the wall number adds creating
the VM and the console output of `sv`'s line and the power-off. Nothing is
tuned yet: `tinyconfig` is `-Os`, and no option was removed for speed.

Two things the console shows that are not failures: the first line printed
is at about 16 ms (`clk: Disabling unused clocks`), because the virtio
console's backlog replay happens before the port joins the driver's console
list and the earlier lines are dropped; and the kernel's own `reboot: Power
down` never arrives, because the VM stops before that late write reaches
the device (a 200 ms grace period in `vzrun` after the guest stopped did not
recover it). `sv`'s line is written synchronously before the `reboot` call
and arrived in every run.

`linux/build.sh` from a clean tree (after `make mrproper`, tarball present)
takes 21 s wall on this machine; a second run with nothing changed takes
1.8 s and rebuilds nothing.
