# 2026-11-06, M1 step 3, apps/hello on the Garden image

Compared M0's Ubuntu kernel in Lima with Garden's kernel booted directly by
Virtualization.framework (`sv` as `/init`). Both used the same `apps/hello` and
cell-to-supervisor path. Tested the shared repository and initramfs-only boot.

| Item | Value |
|---|---|
| Machine | Apple M5 Max, macOS 27.2; `_build/vzrun`, 4 vCPUs, 1 GiB |
| Host kernel | Linux 7.3.3, `linux/garden.config`, **4 KiB pages**, the Garden image |
| Nested | **yes**: Virtualization.framework, then our kernel's KVM, then the cell |
| Counter | `CNTFRQ_EL0` = 24,000,000 Hz |
| Code | M1 step 3 as of `767ca65`, the commit that added this entry |

From the share (`tools/run.sh apps/hello/hello.bin`, image read from
`/garden`):

| Run | sync, ns per round trip | CLOCK cross-check | batched, ns per op | vCPU exits | wall |
|---|---|---|---|---|---|
| 1 | 31,222 | 31,223 ms for 1,000,000 | 33 | 1,001,033 | 31,258 ms |
| 2 | 31,420 | 31,421 ms for 1,000,000 | 33 | 1,001,033 | 31,456 ms |
| 3 | 31,511 | 31,511 ms for 1,000,000 | 35 | 1,001,033 | 31,550 ms |

From the initramfs alone (`console=hvc0 -- /apps/hello.bin`, no share):

| Run | sync, ns per round trip | CLOCK cross-check | batched, ns per op | vCPU exits | wall |
|---|---|---|---|---|---|
| 1 | 34,162 | 34,162 ms for 1,000,000 | 35 | 1,001,033 | 34,199 ms |
| 2 | 32,637 | 32,637 ms for 1,000,000 | 33 | 1,001,033 | 32,673 ms |
| 3 | 33,450 | 33,450 ms for 1,000,000 | 36 | 1,001,033 | 33,490 ms |

Runner start to exit 0 took 31.4 to 34.3 s, including about 0.1 s for boot and
power-off. Synchronous timings matched M0's 33.2 to 33.7 µs under Lima. Nested
exits dominated on both kernels. The two boot sources were within run-to-run
variation on the shared Mac.
