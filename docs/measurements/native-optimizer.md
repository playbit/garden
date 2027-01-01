# 2027-01-01, passes over a program's functions in native G, instructions and size

[`refine.g`](../../src/sys/compiler/ssa/refine.g) and
[`unroll.g`](../../src/sys/compiler/ssa/unroll.g) rewrite every function of a
program that the [native compiler](../native_compiler_plan.md#passes-over-a-programs-functions)
builds. Protecting a packet went from 3.6 times the instructions of the
program built through C to 1.3 times, and opening a project with 500 saves
from 1.9 to 1.4 times. Both are still over the plan's
[limit of 10%](../native_compiler_plan.md#measurements-and-decision-to-switch).

## Instructions

| Work, millions of instructions | Through C | Native, before | Native, after | After ÷ C |
|---|---:|---:|---:|---:|
| QUIC, both ends in one cell, 8 MiB, batch 1 | 1,475 | 5,281 | 1,948 | 1.32 |
| The same, batch 8 | 1,302 | 4,805 | 1,717 | 1.32 |
| Ed25519 signature | 45.19 | 149.21 | 45.94 | 1.02 |
| A key derived through the vault | 0.14 (0.12–0.15) | 0.42 (0.39–0.44) | 0.28 (0.27–0.29) | 2.0 |
| Opening a project with 500 saves, seven runs | 2,493 (2,472–2,600) | 4,845 (4,819–5,049) | 3,467 (3,443–3,552) | 1.39 |

QEMU 11.0.3 ran the guest on one emulated CPU whose clock advances one
nanosecond an instruction (`-accel tcg,thread=single -icount
shift=0,sleep=off`), so the times that the programs print are counts. They
include the kernel's and Bedrock's instructions. They say nothing of caches,
of how many instructions the CPU runs at once or of the GPU. How long the
same work takes with the passes is not measured yet. The
[times before them](native-execution.md) are.

## Size and compile time

| Program, bytes | Before | After |
|---|---:|---:|
| `sys.home` | 2,608,300 | 1,849,932 |
| `sys.home.drawings` | 2,799,820 | 1,968,572 |
| `sys.fs` | 1,066,952 | 766,584 |
| `sys.compositor` | 947,388 | 681,020 |
| `sys.ap` | 481,252 | 331,380 |
| `sys.vault` | 341,476 | 271,204 |
| `sys.gateway` | 238,572 | 190,156 |
| `sys.gpu` | 155,284 | 137,236 |
| `tests.hello` | 72,620 | 72,236 |

The compiler with the passes takes 606 ms (606–644) to compile `sys.fs` once
it is built by itself, against 895 ms (895–979) before. Built by the earlier
compiler it takes 960 ms (960–1,055). These are the least and the range of
eight runs by turns in the build's VM.

## Method

M5 Max (Mac17,7), macOS 27.3.1, 16 KiB pages, Linux 7.3.3 with 4 KiB pages,
four vCPUs, 2 GiB, EL0 without nesting. The programs
through C and those counted before are main's at 1987a13c6. Sizes and compile
times before are those of main's native compiler at 16460c8f8, taken on
Dec 31 under macOS 27.2.
