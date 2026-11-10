# 2026-11-06, M1 step 3, apps/hello on the Garden image

The first cell on the Garden image: `sv` is `/init`, the kernel is ours.
Same `apps/hello` and same cell-to-`sv` path as M0; only the host changed,
from Ubuntu's kernel in the Lima VM to our kernel booted directly by
Virtualization.framework. docs/m1.md acceptance 3 (from the shared
repository) and 4 (from the initramfs alone).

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

`vzrun` start to exit 0 was 31.4 to 34.3 s wall, that is the run plus about
0.1 s of boot and power-off. The synchronous number is the same as under
Ubuntu in the Lima VM (33.2 to 33.7 µs in M0): the cost is the nested exit
through Virtualization.framework, and the guest kernel we boot does not
change it. The spread between the two tables is run-to-run noise on a
shared machine, not the share.
