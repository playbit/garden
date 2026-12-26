# 2026-12-25, default development compiler, build time and execution cost

The installed G compiler meets the measured [switch criteria](../native_compiler_plan.md#measurements-and-decision-to-switch).
Median cold Home builds were 27.2 times as fast and Hello took
25% less time. The compiler payload shrank by 91%.
Each execution median stayed within 10% of the LLVM control.

## Setup

Garden `4744382232fe1d93f184ad3d7a3fc95648da60e4` on Mac17,7 (M5 Max, macOS 27.2, 16 KiB pages).
EL0, Linux 7.3.3 with 4 KiB pages, four vCPUs, 2 GiB, no nesting or
network, disposable 512 MiB disk. Homebrew Clang 23.1.5 built the
support objects for `armv8.2-a+fp16+dotprod+rcpc+crypto`.
The [guest control](../../deps/llvm/guest-package) uses LLVM 23.1.6.
Other qualification tests ran concurrently in separate VMs.
In earlier development runs one LLVM Home build reached the compiler
deadline and a second run was interrupted. The tables use a complete
new series at the commit above, with the same 120 s deadline.

| Input | SHA-256 |
|---|---|
| Imported tree commit | `df46ea43b51588bac6fa3e47cbfdbd82c55269674458df54346e1735274fb972` |
| Hello program | `67ca3af8f1dcaff7b6368606174f5747adc1b1211cce0169a471c22d4256bb4b` |
| Home program | `cd68002389b06642b7e1306fc05bda4b940ed8af72dca63efb8c0b7f55af5c8c` |
| LLVM toolchain | `7f97ea068c0ba24f8ab726cf0a275aa59fafd70846bed5f8c116f95507f7fc2a` |
| Installed G toolchain | `b5a7342c3cc6c3fbe50d4e3566f88277666971046be6fac322dac60fd699ae46` |

| Uncompressed bytes | LLVM | G |
|---|---:|---:|
| Source | 947,448 | 3,259,528 |
| Compiler payload including Source | 36,530,379 | 3,314,068 |
| Complete test initramfs | 151,495,168 | 118,270,976 |

Payload counts Source and every file under `/cc`, `/cc-sdk` and
`/cc-service` once. G embeds the linker objects, target and runtime
in Source. Both images include the startup service, assets, test
programs and [measurement counters](../../tests/compiler/rss.c).
The kernel is separate.

## Requests on a running instance

After `gmake`, run `python3 -Bu tests/compiler/compare.py`. Restore
the same halted disk and profile key for every cold pair. Exclude
one warm-up per compiler. Alternate compilers for ten pairs and
rotate application order. Each cell gives the median and range of ten
requests. Changes compare unrounded medians.

Time the CLI request through receipt and verification of the bytes,
including startup of the job, transport, admission and export.
The first authenticated hit follows reboot from each compiler's
saved disk. The repeat follows immediately. Neither starts a job.
Runtime requests always build and return the verified page hash.

| Request in ms | LLVM | G | Change |
|---|---:|---:|---:|
| Hello cold | 1,245.89 (1,133.09–1,277.55) | 937.09 (821.52–1,037.92) | -24.8% |
| Hello first hit | 329.74 (279.67–367.27) | 347.43 (281.83–378.22) | +5.4% |
| Hello repeat | 307.14 (280.30–341.17) | 315.49 (279.94–337.08) | +2.7% |
| Home cold | 55,506.55 (51,205.36–61,277.78) | 2,043.07 (1,930.94–2,598.81) | -96.3% |
| Home first hit | 369.48 (335.51–409.75) | 361.20 (337.75–430.08) | -2.2% |
| Home repeat | 348.25 (313.23–373.59) | 348.52 (318.78–388.73) | +0.1% |
| Runtime cold | 515.81 (483.48–550.15) | 482.10 (442.56–531.06) | -6.5% |

All 154 requests including warm-up reproduced each toolchain's
outputs. Both compilers emitted identical application trailers.

| Output bytes | LLVM | G |
|---|---:|---:|
| Hello | 61,918 | 25,164 |
| Home | 2,459,068 | 2,161,680 |
| Selectable runtime | 259 | 275 |

The [G driver](../../src/sys/compiler/guest.g) times four parts of
each cold application build. Read includes snapshot decoding and
parsing. Check includes name resolution and specialization. Code
includes lowering, optimization, allocation and encoding. Startup,
independent C admission and export are in the request time only.

| G phase in ms | Hello | Home |
|---|---:|---:|
| Read | 0.29 (0.22–0.35) | 67.71 (62.05–81.53) |
| Check | 1.28 (1.02–1.44) | 266.86 (237.56–306.54) |
| Code | 0.71 (0.59–0.76) | 655.92 (595.51–795.94) |
| Link | 0.63 (0.56–0.72) | 3.18 (2.94–3.75) |

Linux reports separate RSS high-water marks for the compiler child
and its supervisor at reap. These peaks can occur at different times.
Adding them could overstate simultaneous use and would still omit
Source. The harness does not measure the whole build's resident
peak, scratch use or LLVM worker RSS.

| G peak KiB | Compiler child | Supervisor |
|---|---:|---:|
| Hello | 47,914 (42,580–53,380) | 49,208 (45,288–53,380) |
| Home | 81,982 (81,912–82,052) | 45,224 (44,624–45,692) |
| Runtime | 53,510 (52,860–53,884) | 53,510 (52,860–53,884) |

## Execution

Run `python3 -Bu tests/compiler/execution.py --installed` on the
saved binaries. Alternate ten pairs after one warm-up. The guest
times Hello's ring operations. Home uses a fresh offscreen VM per
run, from boot request through the first on-screen report, with
the same companion cells. Read its held memory at that point.

| Workload | LLVM | G | Change |
|---|---:|---:|---:|
| Hello sync ns | 1,105.50 (1,101.00–1,120.00) | 1,109.00 (1,097.00–1,129.00) | +0.3% |
| Hello batch ns | 5.00 (5.00–6.00) | 5.00 (5.00–5.00) | +0.0% |
| Home first frame ms | 425.04 (411.79–438.14) | 423.41 (408.33–492.95) | -0.4% |
| Home held MiB | 156.20 (156.20–156.20) | 155.60 (155.60–155.60) | -0.4% |

The applications use the default runtime page. Measure the selectable
pages separately with `python3 -Bu tests/compiler/test.py` followed
by `python3 -Bu tests/compiler/cycles.py`. These runs at `8aaf520f7`
used the same page bytes as the final requests above.

- LLVM `1f9844d296cb023e335083981dae43540588866e04d4fa22c385c504c4501164`
- G `7da68213aecf9238a762296f802d5011cc77940a8cabdd4c79aa801ce8765ab8`

The [Darwin loop](../../tests/compiler/cycles.c) processes 16 MiB per
observation. Reverse order each round and discard warm-up. Each cell
shows median and range in cycles per byte across ten runs.

| Operation and bytes | LLVM | G | Change |
|---|---:|---:|---:|
| memcmp 16 | 1.75 (1.69–1.80) | 1.71 (1.58–1.77) | -2.24% |
| memcmp 256 | 1.76 (1.56–1.80) | 1.69 (1.57–1.83) | -4.23% |
| memcmp 4096 | 1.34 (1.29–1.43) | 1.33 (1.30–1.50) | -0.91% |
| memcpy 16 | 1.66 (1.60–1.75) | 1.67 (1.56–1.75) | +0.59% |
| memcpy 256 | 1.44 (1.42–1.47) | 1.45 (1.42–1.59) | +0.83% |
| memcpy 4096 | 1.33 (1.30–1.94) | 1.32 (1.29–1.35) | -0.49% |
| memset 16 | 0.83 (0.80–0.95) | 0.85 (0.81–0.90) | +2.44% |
| memset 256 | 0.83 (0.80–0.85) | 0.83 (0.77–0.84) | -0.09% |
| memset 4096 | 0.82 (0.79–0.84) | 0.81 (0.80–0.85) | -1.31% |
