# Measurements

Numbers from `apps/hello` (idea.md section 4). Synchronous = one slot, one
doorbell, one `KVM_RUN` return and re-entry per op. Batched = 1,000 pushed
`NOP`s per doorbell. Both are timed with `CNTVCT_EL0` inside the cell and
cross-checked against two host `CLOCK` calls. Every entry names the machine,
the host kernel, the host page size and whether the host was nested. Any
change on the cell-to-sv path gets a new entry (AGENTS.md section 2.5).

## 2026-11-05, M0, Mac, nested

| Item | Value |
|---|---|
| Machine | Apple M5 Max; Lima VM `garden`, named `os` at the time (`vmType: vz`, nested virtualization on), 4 vCPUs, 6 GiB |
| Host kernel | Ubuntu 24.04, Linux 6.8.0-147-generic, **4 KiB pages** |
| Nested | **yes**: macOS Virtualization.framework, then Linux KVM, then the cell |
| KVM | API 12, IPA size limit 40 bits, preferred target 5 (generic v8) |
| Counter | `CNTFRQ_EL0` = 24,000,000 Hz |
| Code | M0 as of the commit that added this file |

| Run | sync, ns per round trip | CLOCK cross-check | batched, ns per op | vCPU exits | wall |
|---|---|---|---|---|---|
| 1 | 33,220 | 33,220 ms for 1,000,000 | 35 | 1,001,033 | 33,258 ms |
| 2 | 33,680 | 33,680 ms for 1,000,000 | 35 | 1,001,033 | 33,719 ms |
| 3 | 33,436 | 33,436 ms for 1,000,000 | 35 | 1,001,033 | 33,475 ms |

Runs 1 and 2 used an `sv` built inside the VM with Ubuntu clang 18; run 3
used the `sv` built on the Mac with Homebrew clang 22 and no host headers
(M1 step 1, `sv/kvm_abi.h`), on the same VM. Batched is about 950 times cheaper per op than synchronous. The spec asked
for two orders of magnitude.

Baseline for the synchronous number: a four-instruction guest looping on a
doorbell store with the MMU off, no ring and no sv code, measured 33.4 to
34.5 µs per `KVM_EXIT_MMIO` on the same VM (three runs of 200,000 and
1,000,000 exits). The whole synchronous cost is the nested exit; the ring,
the validation and the result write add nothing measurable.

## Raspberry Pi 5, native

Pending: no Pi 5 was reachable when M0 was measured. idea.md expects
single-digit microseconds per synchronous round trip on the Cortex-A76.

## 2026-11-06, M1 step 2, the Garden host image on the Mac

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
| Code | M1 step 2 as of the commit that added this section |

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
