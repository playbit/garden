# 2027-01-01, passes over a program's functions in native G, time, instructions and size

[`refine.g`](../../src/sys/compiler/ssa/refine.g) and
[`unroll.g`](../../src/sys/compiler/ssa/unroll.g) rewrite every function of a
program that the [native compiler](../native_compiler_plan.md#passes-over-a-programs-functions)
builds. Protecting packets went from 3.8 to 4.1 times as long as in the program
built through C to 1.6 times, a signature from 2.6 to 1.5 times and opening a
project with 500 saves from 1.6 to 1.2 times. Those are still over the plan's
[limit of 10%](../native_compiler_plan.md#measurements-and-decision-to-switch).
Describing a frame of changing text is 1.08 times and within it.

## Time

| Work, median (range) | Through C | Native, before | Native, after | After ÷ C |
|---|---:|---:|---:|---:|
| QUIC, both ends in one cell, 8 MiB, batch 1, ms | 55.1 (53.3–59.5) | 211.0 (192.5–221.9) | 88.7 (86.5–90.7) | 1.61 |
| The same, batch 8, ms | 46.5 (45.6–47.8) | 189.7 (166.7–195.4) | 76.9 (75.6–82.2) | 1.65 |
| Ed25519 signature, µs | 1,572 (1,534–1,673) | 4,068 (3,914–4,324) | 2,342 (2,311–2,453) | 1.49 |
| A signature through the vault, µs | 1,574 (1,556–1,676) | 4,189 (4,061–4,353) | 2,422 (2,309–2,519) | 1.54 |
| A key derived through the vault, µs | 25 (24–29) | 36 (34–41) | 32 (31–34) | 1.28 |
| A get of an absent name, µs | 21 (20–26) | 25 (23–30) | 25 (22–32) | 1.19 |
| A put of 528 bytes, one commit, µs | 8,225 (8,112–8,761) | 8,742 (8,107–8,860) | 8,736 (8,105–8,856) | 1.06 |
| Opening a project with 500 saves, ms | 153.7 (153.3–154.6) | 247.9 (246.1–251.1) | 183.7 (182.4–188.5) | 1.20 |
| `text_feed`, the client's frame, µs | 1,594 (1,549–2,958) | 3,398 (3,306–4,345) | 1,724 (1,705–2,558) | 1.08 |
| `text_wave`, placing 348 quads, µs | 251 (240–261) | 474 (466–488) | 267 (263–268) | 1.06 |
| `text_wave`, placing 5,568 quads, µs | 3,710 (3,607–3,744) | 7,528 (7,397–7,777) | 4,134 (4,118–4,162) | 1.11 |
| The same, frame through the queue, µs | 6,034 (5,909–6,068) | 10,470 (10,422–10,881) | 6,503 (6,414–8,201) | 1.08 |

QUIC and the vault ran nine times and the others seven, each round with all
three by turns after one round to warm up. Every run was a boot of its own.
The Mac's load was 5 to 8. A frame of `text_feed` still takes 16.7 ms to
reach the display in all three, which is the display's own pace.

The signature takes 1.02 times C's instructions and 1.49 times its time, and
QUIC differs in the same direction, so native code runs fewer instructions a
cycle there. Why is not looked into.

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
of how many instructions the CPU runs at once or of the GPU.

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
through C and those timed and counted before are main's at 1987a13c6. Sizes and compile
times before are those of main's native compiler at 16460c8f8, taken on
Dec 31 under macOS 27.2.
