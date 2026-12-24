# 2026-12-24, installed compiler qualification, time and memory

## Decision

Keep the installed compiler selected. The G candidate cut median cold
Home build time by a factor of 25.2 and Hello by 26%. Its compiler
payload is about a tenth as large. Hello and Home execution met the
[proposed budgets](../native_compiler_plan.md#measurements-and-decision-to-switch).
The selectable G runtime missed the 10% limit on all three sizes of
`memcmp` and `memset`.

The release, boot grants and budget are unchanged. The G candidate
still needs the C admission check, the checked stream for an explicitly
selected runtime and the service startup handshake. It is linked into
a separately signed test copy of Source. A change to the installed
compiler would require its own integration review.

## Setup

Garden `512c95c82` on Mac17,7 (M5 Max, macOS 27.2, 16 KiB pages).
[Garden VM](README.md#the-usual-machine), EL0, no nesting or network,
Linux 7.3.3 with 4 KiB pages, four vCPUs and 2 GiB. The profile used
a disposable 512 MiB disk. Homebrew Clang 23.1.5 built the support
objects for `armv8.2-a+fp16+dotprod+rcpc+crypto`. The installed
[guest package](../../deps/llvm/guest-package) uses LLVM 23.1.6.

| Input | SHA-256 |
|---|---|
| Imported tree | `60704dc76ed98f508fc3929966dce3684c3026fec5e3251836a2e6b8a700ed23` |
| Hello program | `67ca3af8f1dcaff7b6368606174f5747adc1b1211cce0169a471c22d4256bb4b` |
| Home program | `17dda1a7b50b3cb333d5b18d78e5c2147e87fc36a9fdbf021b22715a1bf6175b` |
| Installed toolchain | `e0ef1221c99cf9a62b67779b9044cbcf5da90f739cf871eb198be4ae0df881c0` |
| Candidate toolchain | `81556da30949c7079b81ea77f10f05ee99270dbc7eab04d6f2e99da21a4c303d` |
| Reordered support | `c836a2d547edebff918f0ea19cd3112cc454ca0df32282305777d200b2a1cb08` |

| Bytes | Installed | G candidate |
|---|---:|---:|
| Source | 947,384 | 3,575,592 |
| Compiler payload including Source | 36,530,044 | 3,624,539 |
| Complete test initramfs | 148,869,632 | 115,956,224 |

Count uncompressed files once. The payload adds `/cc-service`, `/cc-sdk`
and all files under `/cc` to Source. Both include the 48,304-byte
service, 611-byte object manifest and 32-byte SDK identity. The G
candidate includes its runtime page, target and 631,372-byte object
bundle inside Source. The installed image includes the 34,843,832-byte
LLVM executable. The candidate measurement image also includes the
[reap counters](../../tests/compiler/rss.c). Both images include
unrelated test cells and assets. Neither size includes the kernel.

## Request through verified result

After `gmake`, run `python3 -Bu tests/compiler/compare.py`. Restore the
same halted disk and profile key for each cold build. Warm up once
and keep a separate authenticated disk per toolchain. Alternate
compilers for ten pairs and rotate the two applications. Some
qualification tests ran concurrently on separate disks. Each entry
gives the median and range of ten observations in milliseconds.

The timer starts before the CLI request on a running instance.
It includes starting the job, transport, preparation, compilation,
admission, export, hashing and comparison with the reference bytes.
The first hit follows reboot and the second immediately repeats it.
Neither hit starts a job. Runtime requests always build and return
the hash of the verified page. They run after the two applications.

| Workload | Compiler | Bytes | Cold ms | First hit ms | Repeat ms |
|---|---|---:|---:|---:|---:|
| Hello | Installed | 61,918 | 1,121.01 (1,093.36–1,155.27) | 295.80 (279.71–324.21) | 281.09 (277.04–284.59) |
| Hello | G | 25,152 | 832.31 (813.25–898.65) | 300.89 (278.81–321.62) | 282.42 (279.82–294.30) |
| Home | Installed | 2,438,548 | 46,761.01 (45,541.45–49,518.83) | 336.38 (315.32–354.21) | 312.52 (308.31–315.21) |
| Home | G | 2,143,584 | 1,854.68 (1,791.79–1,968.44) | 337.36 (317.61–360.20) | 313.48 (308.02–317.06) |
| Runtime | Installed | 259 | 467.50 (462.91–474.66) | — | — |
| Runtime | G | 215 | 441.38 (436.48–453.25) | — | — |

All 154 requests including warm-up returned the same digest for each
workload and toolchain. Both compilers produced identical application
trailers. The G child's peak RSS at reap in KiB across the ten cold
builds was 48,098 (42,964–53,312) for Hello and 97,136 (96,964–97,224)
for Home.

## Phase and memory probes

For attribution, run one additional cold request of each kind in
separately signed images with temporary guest clock probes. Check the
application bytes and runtime hashes against the paired runs. These
single observations in ms explain where time goes. They are outside
the ten pairs and cannot establish a speedup on their own.

| Source phase | Installed Hello | G Hello | Installed Home | G Home | Installed runtime | G runtime |
|---|---:|---:|---:|---:|---:|---:|
| Reload after miss | 187.44 | 189.65 | 188.87 | 192.41 | — | — |
| Canonicalize and parse | 325.26 | 332.03 | 329.00 | 334.72 | 156.70 | 158.06 |
| Check and prepare input | 2.46 | 0.71 | 105.99 | 69.26 | 2.34 | 0.70 |
| Submit through result | 305.72 | 4.63 | 44,043.47 | 888.00 | 29.08 | 1.75 |
| Admission and cache reply | 0.43 | 0.36 | 4.11 | 4.24 | 0.40 | 0.42 |

In [Source](../../apps/source.c) time from the miss through the start of
`build_files`, then that call, then through preparation of the translation
unit or frozen records. Submission includes startup and transfer.
Time admission from the call to `job_answer` through the cache reply.
Runtime export goes directly through `export_cached` after compilation.
These intervals exclude the initial request, lookup for applications
and return transport.

Inside submission the installed [worker](../../linux/compiler/service.c)
spent 303, 44,012 and 28 ms in compilation for Hello, Home and the
runtime. Linking took 2, 13 and 1 ms. Those are wall times from
starting each phase through child exit. The packaged LLVM compiler
does not expose separate pass times through this interface.

| Inside the G child, ms | Hello | Home |
|---|---:|---:|
| Read and parse records | 0.37 | 61.90 |
| Bind, check and specialize | 1.37 | 225.27 |
| Lower functions | 0.15 | 127.78 |
| Select instructions | 0.01 | 7.09 |
| Allocate registers | 0.17 | 248.09 |
| Encode and add to object | 0.14 | 181.00 |
| Remaining program work | 0.20 | 29.14 |
| Link and prepare output | 0.61 | 2.84 |

Time [the reader](../../src/tests/compiler/scan.g) through snapshot
creation and parsing, then through checking before object creation.
Accumulate lowering and object insertion at
[`emit_entry`](../../src/sys/compiler/program.g). Subtract selection
and allocation in [`arm64.app`](../../src/sys/compiler/arm64.g) from
object insertion to count encoding and bookkeeping once. Applications
skip the standalone runtime optimizer. In a second runtime probe,
[`guest.runtime`](../../src/tests/compiler/guest.g) spent 366 µs
building SSA, 244 µs optimizing, 66 µs allocating registers, 131 µs
in the rest of selection and emission and 12 µs validating the page.

| Peak, KiB | Guest RSS sample | Compiler RSS | Linker RSS | Job tmpfs | Source charge |
|---|---:|---:|---:|---:|---:|
| Installed Hello | 225,672 | 40,236 | 14,440 | 260 | 260,233 |
| G Hello | 184,984 | 43,268 | — | — | 381,347 |
| Installed Home | 982,772 | 773,964 | 31,016 | 20,236 | 260,233 |
| G Home | 282,536 | 96,996 | — | — | 884,019 |
| Installed runtime | 216,296 | 33,192 | 14,280 | 20 | 260,233 |
| G runtime | 181,792 | 43,024 | — | — | 315,991 |

Sample guest userspace by summing Linux `VmRSS` about every 5 ms,
excluding the sampler. Shared pages can count more than once and the
sample can miss short peaks. Use `wait4` for each child high water mark.
Sample the worker's scratch mount with `statvfs` at each phase exit.
It holds the input, object and output. Transient files can escape
this count. G links in process and uses Memory objects for scratch.

Record the largest `share_held` observed immediately after additions
to Source's share, including nested charges at those points. This
counts reserved capacity even when pages are untouched. Source held
254 MiB after each installed job and 264 MiB after each G job. The
G Home build reached about 863 of 904 MiB, leaving little room for
larger inputs. The installed worker runs outside that share. Its
memory appears in the guest RSS sample. No limit was changed.

## Execution

Run `python3 -Bu tests/compiler/execution.py --installed` using the
binaries exported above. Alternate ten pairs after warm-up with the
same companion cells. Guest clocks measure Hello. Home spans a fresh
boot request through the first on-screen report, including VM startup.
Read the charge to Home's memory share with `garden cells` after that
report. This includes Memory objects and capability tables.

| Workload | Installed | G candidate | Median change |
|---|---:|---:|---:|
| Hello sync, ns | 1,043.00 (1,032.00–1,047.00) | 1,036.50 (1,026.00–1,044.00) | -0.6% |
| Hello batch, ns | 5.00 (5.00–5.00) | 5.00 (5.00–5.00) | 0.0% |
| Home frame, ms | 466.25 (456.06–468.86) | 466.45 (460.34–469.71) | 0.0% |
| Home held, MiB | 156.20 (156.20–156.20) | 155.60 (155.60–155.60) | -0.4% |

In separate boots with the same charge probe, Hello reached 3 MiB
installed and 1 MiB with G. Both exited successfully. The build table
gives the sizes of the binaries run here.

## Runtime loops

Run the [compiler input test](../../tests/compiler/test.py), then
`python3 -Bu tests/compiler/cycles.py`. The control and pass 4 page
hashes match the runtime requests above, respectively
`1f9844d296cb023e335083981dae43540588866e04d4fa22c385c504c4501164` and
`85137142ab6cef60461ab3e8d4717a29545fa8f2189a94a21eb64454af10a04f`.
The two exported applications in each pair use the same default page.
The following measures the separately built selectable pages.

Use the [Darwin leaf loop](../../tests/compiler/cycles.c) on the same
Mac. Reverse the order each round, exclude warm-up and report cycles
per byte across ten runs per size. Percentages use the displayed
medians. The denominator is 16 MiB processed per run.

| Operation and bytes | Installed | G candidate | Median change |
|---|---:|---:|---:|
| memcmp 16 | 1.60 (1.53–1.72) | 2.65 (1.84–2.72) | +65.6% |
| memcmp 256 | 1.50 (1.49–1.57) | 2.40 (2.32–2.43) | +60.0% |
| memcmp 4096 | 1.28 (1.27–1.30) | 2.27 (1.74–2.31) | +77.3% |
| memcpy 16 | 1.59 (1.49–1.66) | 1.66 (1.62–1.71) | +4.4% |
| memcpy 256 | 1.40 (1.39–1.42) | 1.41 (1.39–1.42) | +0.7% |
| memcpy 4096 | 1.28 (1.26–1.29) | 1.28 (1.26–1.29) | 0.0% |
| memset 16 | 0.77 (0.75–0.89) | 1.63 (1.59–1.67) | +111.7% |
| memset 256 | 0.77 (0.76–0.79) | 1.41 (1.40–1.43) | +83.1% |
| memset 4096 | 0.77 (0.75–0.79) | 1.27 (1.26–1.29) | +64.9% |

The misses are in the generated leaf routines, independent of the
store, admission and startup. Decode the two pages with
[`arm64.decode`](../../tests/compiler/arm64.py). For equal bytes the
installed comparison advances its pointers in the loads and tests
the count as it decrements it. G uses indexed loads, a separate
increment, a bound check and a jump back. The installed fill loop
writes four bytes per trip and the G loop writes one. Pass 3 already
took 2.28 and 1.30 cycles per byte at 4096 bytes for compare and fill.
Pass 4 kept those loop shapes. The next place to work is runtime
loop selection and branch layout in the AArch64 emitter.
