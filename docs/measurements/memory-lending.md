# 2026-12-12, G Memory lending, round trip through a pixel worker

Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages, Virtualization.framework,
Garden Linux 7.3.3 with 4 KiB pages, four vCPUs, 2,048 MiB, EL0 cells
with nesting off. Headless boots on a shared Mac, each with a fresh
throwaway clone of the store.

## Pixel worker

Run `gmake` then `./run.sh incognito=1 _build/tests/lend_bench.g.bin`.
[The G program](../../src/tests/lend_bench.g) inverts the RGB channels
of every u32 pixel, retaining alpha. Each round ends with the result
accessible to the original cell.

* **Lend** sends the Memory, waits for its return with `await m` and
  maps it again. The worker maps and inverts, then drops its grant.
* **Move** sends the Memory, receives it on a second channel and maps
  it again. The worker maps and inverts, then sends the handle back.
* **Copy** keeps two buffers mapped. Each cell has a READ clone of the
  other's buffer. The worker copies in, inverts and signals completion.
  The caller copies back. Two integer messages synchronize each round.

Boots run in increasing size order and in the column order shown. Each
case uses one worker cell. Allocation, worker startup, initialization
and one warm-up round precede the timed loop. The caller checks every
pixel after timing. All mappings use ordinary shared typed access.
The guest counter measures elapsed time, including waits. Each entry
is the median of seven boots' means in µs per round, with minimum and
maximum in parentheses. All boots finished and verified the pixels.

| Buffer | Rounds | Lend | Move and return | Copy |
|---|---:|---:|---:|---:|
| 4 KiB | 128 | 35.01 (32.67–36.56) | 30.51 (28.79–32.63) | 3.52 (3.41–3.66) |
| 64 KiB | 64 | 41.97 (40.09–43.99) | 45.05 (43.26–47.08) | 15.53 (14.92–15.65) |
| 256 KiB | 32 | 55.93 (55.11–58.25) | 54.10 (52.14–58.69) | 51.88 (50.02–52.28) |
| 1 MiB | 16 | 118.30 (115.51–128.72) | 115.30 (109.50–127.08) | 195.85 (194.49–204.85) |
| 4 MiB | 8 | 359.35 (346.60–368.39) | 351.59 (346.46–359.89) | 806.37 (790.18–825.22) |

Copying had the lowest median through 256 KiB. Both handle protocols
took less time at 1 and 4 MiB. The measured sizes place the crossover
between 256 KiB and 1 MiB for this worker. At both larger sizes the
ranges for lending and moving overlap. The distinction for a caller
is what happens when a worker exits without sending a reply. Bedrock
returns the loan automatically.

## Hello

Five alternating pairs of `tests/hello.bin` boots in the same sitting.
The saved image before C3 was built at `d2c7bcfd` (C2a). The C3 image
also includes the store change in `133c0904`. Each used the same kernel,
runner and C hello binary, which does not link the generated G scheduler.
The before run selected the saved initramfs with the same runner arguments
as `./run.sh incognito=1 _build/tests/hello.bin`. All ten boots completed
one million synchronous and one million batched NOPs (1,000 per doorbell).
These are control measurements on the shared host.

| Image | Synchronous µs/op, median (range) | Batched ns/op, median (range) |
|---|---:|---:|
| Before | 1.117 (1.113–1.130) | 5 (5–6) |
| C3 | 1.111 (1.109–1.113) | 5 (5–5) |
