# 2026-12-31, Garden's programs through C and native G, execution time

Work that keeps the CPU busy takes up to 3.7 times as long in the programs
that the [native compiler](../native_compiler_plan.md) builds. All rows but
three miss the plan's [limit of 10%](../native_compiler_plan.md#measurements-and-decision-to-switch):
a commit, a frame through the display and an upload.

| Workload, median (range) of ten pairs | Through C | Native | Ratio |
|---|---:|---:|---:|
| QUIC, both ends in one cell, 8 MiB, batch 1, ms | 53.9 (53.0–59.1) | 190.0 (179.8–201.0) | 3.52 |
| The same, batch 8, ms | 46.0 (44.7–52.5) | 171.3 (164.9–177.6) | 3.72 |
| Ed25519 signature through the vault, ms | 1.55 (1.49–1.66) | 4.05 (3.88–4.27) | 2.61 |
| `text_feed`, the client's work for a frame, ms | 1.63 (1.56–1.66) | 3.36 (3.29–3.45) | 2.06 |
| `text_feed`, a frame through the display, ms | 16.67 (16.66–16.68) | 16.66 (16.65–16.67) | 1.00 |
| `text_wave`, 348 glyphs, a frame through the GPU, ms | 1.12 (1.05–1.27) | 1.38 (1.36–1.58) | 1.23 |
| `text_wave`, 5,568 glyphs, a frame through the GPU, ms | 9.19 (8.48–9.59) | 13.84 (13.09–14.53) | 1.51 |
| Opening a project with 500 saves, ms | 172 (164–194) | 257 (252–399) | 1.49 |
| The vault's put of 528 bytes, one commit, ms | 8.84 (8.21–9.02) | 8.79 (8.15–8.84) | 0.99 |
| Echo of 4 MiB from a peer on the Mac, ms | 272 (261–280) | 308 (293–320) | 1.13 |
| Upload of 32 MiB to that peer, ms | 985 (904–1,060) | 1,011 (968–1,131) | 1.03 |

`text_feed` changes 48 rows of text in every frame. It keeps 60 frames a
second both ways.

## Why

The compiler's passes that fold constants, share values and remove checks
run on the [three memory loops](native-loops.md) of the runtime only.
[`optimize`](../../src/sys/compiler/ssa.g) refuses a function of a program.
The machine code of the QUIC benchmark shows what stays in: a bounds check
where the index and the length are both constants, a call where Clang puts a
function of a few lines in its caller, and small records copied through
memory more than once. The earlier [comparison](native-default.md) covered
the memory loops, Hello and Home's first frame, and none of these.

## Method

M5 Max (Mac17,7), macOS 27.2, 16 KiB pages, Linux 7.3.3 with 4 KiB pages,
four vCPUs, 2 GiB, EL0 without nesting. Load average 5 to 7.

Through C is main at 9790609ee. Native is that commit with the change that
builds the image natively. Both sets of programs ran on main's kernel,
Bedrock and init, by turns, and each pair swapped the order. One warm-up
round was left out. For the two text programs the compositor and the GPU
cell were of the same build as the program. For the project it was the
filesystem service alone, on a disk that it had made. For the echo and the
upload it was the QUIC provider alone.

```sh
gmake quic-bench
./run.sh incognito=1 _build/tests/vault_bench.g.bin
./run.sh incognito=1 compositor=0 gpu=2 _build/apps/compositor.g.bin _build/tests/text_feed.g.bin _build/apps/gpu.g.bin
./run.sh incognito=1 compositor=0 gpu=1 _build/tests/text_wave.g.bin _build/apps/gpu.g.bin
python3 tests/record-lookup.py
gmake quic-echo QUIC_CASE=stream QUIC_PROVIDER=_build/apps/quicprovider.g.bin
gmake quic-echo QUIC_CASE=upload QUIC_PROVIDER=_build/apps/quicprovider.g.bin
```
