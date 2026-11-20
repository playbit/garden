# 2026-11-19, revoking a populated mapping from a running EL0 cell

The userspace supervisor can take a ramfs mapping out of its child's
address space with one synchronous ioctl. The child can be executing a
load from that mapping when the call starts. Linux performs the page
table teardown and TLB invalidation. Garden's supervisor, capability
tables and storage stay in userspace.

## The interface

`ioctl(backing_fd, GARDEN_REVOKE, &request)` takes a pidfd, address and
byte length. The caller must hold a writable descriptor on the backing
file, be the target's direct parent (any thread in its thread group),
and pass Linux's ptrace attach access check. The pidfd identifies the
task across PID reuse. Under the target address space's write lock the
handler checks that exactly one shared VMA matches the address, length,
file and starting file offset zero. It calls Linux's existing
`do_munmap` under that same lock. A mismatched or already-removed
mapping returns `ENOENT`. Bounds and backing identity are checked
before any page table is changed.

The kernel change is **60 physical lines**, including comments and
blank lines. The handler and its includes occupy 47, the shared arm64
ABI header 11, and ramfs needs two lines to include and register it.
Linux already provides the mm reference, VMA lock and page-table walker.
The EL0 supervisor, workers and benchmark added 216 lines of C, headers
and assembly and removed eight, including timing and checks. The build
and run scripts are additional. The Mac build script inserts
the two lines in a private copy of Linux 7.3.3, leaving the regular
Garden image on its stock kernel.

This prototype revokes one virtual mapping. A second mapping of the
file retains its rights. A cell allowed to make arbitrary Linux
syscalls could split or move the mapping before the call, or reopen
the file afterward. An identical remap of the same file at the same
address has no generation to distinguish it. Production capability
revocation would have to control those operations. Garden's ordinary
KVM cells already confine them.

## The experiment

Apple M5 Max (Mac17,7), macOS 27.2. Each timed boot used the identical
experimental Linux 7.3.3 image under Virtualization.framework, 4 KiB
Linux pages, four CPUs, 10,240 MiB RAM, and a fresh 16 GiB sparse disk.
KVM ran nested. Twelve rounds used all six boot orders twice. After each
timed boot, a fresh stock-KVM boot checked the committed 64 MiB. The two
controls were the KVM and cooperative EL0 workloads from
[the original experiment](el0-process-cells.md).

All three cases populate and check one word per 4 KiB page. A second,
unmapped read capability keeps the object alive. Cell B continually
samples its counter and reports its longest gap during the operation.
A second interval of matched duration repeats the sampling with no
unmap. The remote case runs as follows.

1. Cell A and the supervisor finish setup, with B already sampling.
   A enters a load loop. After 256 successful loads, sv issues the ioctl
   from its own address space. A neither reads a command nor calls the
   kernel to unmap.
2. The loop exits when its load raises SIGSEGV with `SEGV_MAPERR` at
   the exact instruction and virtual address. A waits for sv to publish
   completion. The end-to-end timing includes observing both events.
   The supervisor also measures just the ioctl with CLOCK_MONOTONIC.
3. After timing, another load from the revoked address must fault the
   same way. A drops the old capability, maps the retained one and
   checks every populated word. The kernel then revokes this read-only
   mapping in a second live-load test outside timing. The harness also
   checks refusals for a different backing, a shortened range, a
   non-child and a repeat call.

## Results

Each entry is the median across the twelve timed boots of that kind,
with the full range in parentheses. All 36 timed boots and all 36 cold
reopens passed.

| 1 GiB populated, backing retained | Nested KVM | Cooperative EL0 | Running EL0, remote revoke |
|---|---:|---:|---:|
| End-to-end unmap, ms | 64.82 (60.46–93.80) | 6.05 (5.73–9.62) | 6.06 (5.62–7.02) |
| Neighbor's longest gap, µs | 29,061 (26,611–44,564) | 33.73 (24.50–136.58) | 35.83 (31.63–52.13) |
| Neighbor's longest gap during control, µs | 136.83 (74.63–5,055.83) | 36.77 (28.00–620.88) | 37.62 (28.54–1,222.04) |

The remote ioctl itself took 6.02 ms (5.59–6.97). The neighbor's
largest gap in any of the twelve remote revocations was 52.13 µs.
The cooperative and remote EL0 medians were both near their no-unmap
controls. On this nested Mac the KVM neighbor stalled for at least
26.61 ms in every 1 GiB revocation. These measurements give no bound
on host scheduling latency or on a different machine.

At 128 MiB the end-to-end medians were 3.65 ms with KVM, 0.871 ms
with cooperative EL0 and 0.771 ms with remote revoke (0.727 ms
inside the ioctl). The neighbor's median gaps were 57.81, 11.13 and
1.44 µs respectively. Each range overlapped its control.

An earlier twelve rounds exercising the writable grant alone also
completed. The 1 GiB neighbor medians there were 32.21 ms, 48.15 µs
and 50.63 µs respectively. The table above is the final kernel, which
also accepts a shared mapping made through a read-only descriptor.

After linking the ramfs storage fix into the EL0 supervisor, another
six rounds covered every order once.
All 18 cold reopens passed. Remote revoke took 5.98 ms end to end,
5.95 ms inside the ioctl. The neighbor's median longest gap was
34.81 µs (28.29–141.25 µs), against 39.15 µs in its control.
Cooperative EL0 gave 32.67 µs and nested KVM 30.90 ms during revocation.
[Storage PR #249](https://github.com/rsms/garden/pull/249).

## The high address

Garden's kernel configuration selects 48-bit virtual addresses.
Linux arm64's per-process translations use TTBR0. The process's
exclusive upper bound is `1 << 48`. The address
`0xffff_0000_0000_0000` selects TTBR1, whose upper range Linux
reserves for kernel mappings. Root and a fixed-address mmap request
use the same process address limit. Top-byte tagging leaves bit 55,
which selects the translation table, intact. Increasing the supported
user VA width also keeps the low and high ranges distinct.
[Linux arm64 memory layout](https://docs.kernel.org/arch/arm64/memory.html)
and [tagged-address ABI](https://docs.kernel.org/arch/arm64/tagged-address-abi.html).

With identical `MAP_FIXED_NOREPLACE` flags the EL0 worker mapped, wrote
and reread a page at `0x0000_e000_0000_0000`. Linux returned
`ENOMEM` for one page at Garden's upper-half heap base. An EL1 Garden
cell installs its own TTBR1 in `cell/mmu.S`, so it can put its heap
there. A stable low-half address can provide the same fixed-address
property for EL0. Heap data that embeds an old absolute pointer would
need a compatibility decision if Garden changed that base.

## Reproduce

On the Mac, starting from the stock kernel build, run the following.
The kernel script also accepts the path to a separate, previously
built pristine Linux 7.3.3 tree.

```sh
gmake -j8 el0-bench
tools/el0/revoke-kernel.sh
tools/el0/run.py --revoke 12
```
