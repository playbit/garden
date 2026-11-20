# 2026-11-20, sole supervisor control over EL0 mappings, 1 GiB live revoke

On an M5 Max, confining a native Linux task left the median cost of revoking a
populated 1 GiB mapping near 5.7 ms. The other cell's median maximum gap stayed
within 3 µs of its matched idle control in both EL0 modes.

## What holds the mappings

The single-threaded static launcher sets up the cell's fixed stack and signal
handler before executing any app instruction. From that stack it unmaps the
upper half of TTBR0, including Linux's grow-down stack and signal trampoline.
A signal returns via a stub in the launcher. It closes every descriptor except
a read end and a write end of two ordinary pipes and enters Linux's irreversible
strict seccomp mode. Its next step is to acknowledge the seal to the supervisor.
From there the task may read, write, exit or return from a signal. It holds no
backing descriptor and no VMA that can grow on a fault. The kernel can still
fault pages into an existing grant. [Linux seccomp](https://man7.org/linux/man-pages/man2/seccomp.2.html).

The userspace supervisor chooses each subsequent range, backing offset and
access mode from its capability tables. An ioctl on a writable ramfs
descriptor installs a shared, read-only or read-write mapping in a strict
direct child identified by pidfd. The kernel checks ptrace access and file
bounds. A workqueue task borrows the child's mm to run Linux's mmap with
MAP_FIXED_NOREPLACE. Each grant has a distinct open file description so
adjacent slots cannot silently merge. The matching revoke checks file,
offset, address and length under the target mm's write lock and calls
do_munmap. Neither operation runs code in the child. The supervisor validates
doorbells and reported faults from the pipe, treating a fault report as a
request for access which still requires the cell's own space window and rights.

Against the [revoke-only prototype](el0-remote-revoke.md), the private kernel
interface grew from 60 to **115 physical lines**, including comments and blank
lines. The handler is 101, the shared request header 12, and the ramfs hook
two. The fixed-address native launcher, supervisor backend and assembly added
283 lines and removed 60 in this iteration, including payload loading, address
translation, grant tracking and checks. Benchmark code and build scripts are
separate. The production kernel uses its stock ramfs.

The optional launcher accepts a flat AArch64 function up to 2 MiB at
0x40000000, with the boot-info pointer in x0. It can return to exit. The
separately supplied payload runs after the common heap initialization.
This experiment implements the two benchmark roles and the raw entry point.
A full cell loader, preemption of an unresponsive cell and the rest of
Garden's process ABI are outside this measurement.

## Sixteen pairs

Apple M5 Max (Mac17,7), macOS 27.2, Virtualization.framework, Linux 7.3.3
with 4 KiB pages, four vCPUs and 10,240 MiB. EL0 runs directly inside that
Linux guest. Both modes used the same experimental kernel and benchmark, with
a fresh 16 GiB sparse disk per timed boot. The order alternated each round.
Both modes used the merged ramfs storage change. [PR 249](https://github.com/rsms/garden/pull/249).

Cell A wrote and verified one word per 4 KiB page and retained the backing
through a second capability. While A continually loaded from the mapping,
the supervisor revoked it. A verified the load faulted and subsequently
verified every page through the retained grant. Cell B sampled the counter
throughout and repeated the sampling for an interval of matched duration
without an unmap. The table gives medians across boots and full ranges.
All 32 disks reopened in fresh stock KVM boots. Each followed a raw heap
pointer committed by EL0 and checked all 64 MiB of committed space data.

| Per boot | Unrestricted EL0, remote revoke | Strict EL0, remote revoke |
|---|---:|---:|
| 1 GiB unmap end to end, ms | 5.628 (5.409–6.940) | 5.697 (5.394–6.100) |
| Revoke ioctl alone, ms | 5.603 (5.388–6.890) | 5.669 (5.372–6.080) |
| Neighbor's maximum gap, µs | 27.21 (22.50–244.29) | 28.94 (21.75–57.75) |
| Neighbor's maximum gap during its control, µs | 29.58 (22.42–593.21) | 28.25 (21.75–133.38) |
| Two-cell request/reply, µs | 60.27 (57.62–64.76) | 60.97 (54.51–69.64) |
| First write after commit, µs per 2 MiB block | 223.53 (137.94–788.62) | 266.18 (87.65–541.02) |

Within each pair the median change in unmap time was +9.6 µs, with nine of
sixteen confined runs slower. The median change in the neighbor's maximum gap
was +1.54 µs, with eight runs slower. There was no repeatable additional
neighbor stall in this series. The first-write results varied substantially
between boots.

## Six three-way rounds

A second series used the final binaries with nested KVM, unrestricted remote
EL0 and confined remote EL0. Six rounds covered all six boot orders on the
same experimental kernel. Every one of the 18 disks passed the stock KVM
reopen. Each row is the median of six boots per backend.

| Per boot | Nested KVM | Unrestricted EL0 | Strict EL0 |
|---|---:|---:|---:|
| Two-cell request/reply, µs | 69.97 | 63.61 | 69.71 |
| First write after commit, µs per 2 MiB block | 361.28 | 310.19 | 247.85 |
| 1 GiB unmap end to end, ms | 61.964 | 6.030 | 6.196 |
| Neighbor's maximum gap, µs | 25,679.69 | 41.23 | 42.31 |
| Neighbor's maximum gap during its control, µs | 92.58 | 42.62 | 39.98 |

During revocation the KVM neighbor's maxima ranged from 23.24 to 27.84 ms.
The confined EL0 neighbor's maxima ranged from 25.25 to 77.75 µs. Neither
series sets a bound on scheduling latency.

Reproduce with `gmake el0-bench`, `tools/el0/revoke-kernel.sh` and
`python3 tools/el0/run.py --strict 16`. Run `tools/el0/native.py --check`
to boot the direct-syscall controls individually, or pass the path to a flat
native function. Adding `--revoke` to the strict benchmark includes nested KVM.
