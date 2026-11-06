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
