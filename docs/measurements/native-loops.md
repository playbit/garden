# 2026-12-24, native G runtime loops, cycles per byte

All nine cases met the [proposed execution budget](../native_compiler_plan.md#measurements-and-decision-to-switch)
on this machine. Before this change, comparison and fill exceeded the
10% allowance at every size, as in [N8.7](native-installed.md#runtime-loops).

## Method

Apple M5 Max, 18 logical CPUs, 128 GiB RAM, Darwin 27.2.0,
macOS 27.2 (26B123), 16 KiB pages, no nesting. The three
[stock code graph hashes](native-runtime.md) and Mac cell ISA
`0x001097fb` match N0. Homebrew Clang 23.1.5 built the C control.
Apple Clang 21.0.0 built the [Darwin harness](../../tests/compiler/cycles.c).
Darwin `/usr/bin/time -l` counts cycles for the entire process, including
startup, the calling loop and return checks. The VM, compiler and store
are outside the measurement.

After `gmake`, run `python3 -Bu tests/compiler/test.py` and
`python3 -Bu tests/compiler/cycles.py` on Apple silicon. The harness
uses hot disjoint buffers, equal inputs for comparison and a fill value
of `0x181`. Each process handles 16 MiB. Reverse the order of the
control and passes 0 through 4 on alternate rounds. Discard the first
round. Report the median (minimum–maximum) of ten runs, in cycles per
byte. Compare each pass 4 median with the control from its own run.
The last column uses unrounded medians.

## Results

The first pair of columns uses `91505bca5`. The second pair uses
`03f1d0f1b` on the same runtime source. Run-to-run variation affects
the control too.

| Operation and bytes | C before | G before | C after | G after | G vs C after |
|---|---:|---:|---:|---:|---:|
| memcmp 16 | 1.82 (1.71–1.86) | 2.70 (2.27–2.96) | 1.79 (1.73–1.84) | 1.83 (1.65–1.86) | +2.24% |
| memcmp 256 | 1.85 (1.74–1.93) | 2.63 (2.56–2.67) | 1.72 (1.60–1.88) | 1.78 (1.64–1.89) | +3.35% |
| memcmp 4096 | 1.56 (1.49–1.63) | 2.52 (2.44–2.55) | 1.55 (1.46–1.61) | 1.54 (1.40–1.60) | -0.78% |
| memcpy 16 | 1.81 (1.74–1.95) | 1.89 (1.82–1.96) | 1.76 (1.66–1.87) | 1.77 (1.71–1.82) | +0.60% |
| memcpy 256 | 1.74 (1.60–1.92) | 1.65 (1.58–1.69) | 1.79 (1.62–1.93) | 1.60 (1.49–1.68) | -10.50% |
| memcpy 4096 | 1.69 (1.47–1.79) | 1.53 (1.47–1.62) | 1.57 (1.46–1.70) | 1.47 (1.36–1.53) | -6.15% |
| memset 16 | 1.06 (0.91–1.15) | 1.92 (1.76–2.03) | 0.97 (0.88–1.00) | 0.97 (0.87–1.02) | -0.37% |
| memset 256 | 1.04 (1.02–1.12) | 1.69 (1.59–1.85) | 0.92 (0.83–0.97) | 0.92 (0.91–1.03) | +0.15% |
| memset 4096 | 1.02 (0.94–1.12) | 1.56 (1.49–1.66) | 0.87 (0.83–0.99) | 0.85 (0.81–0.93) | -2.38% |

The largest median regression was 3.35% for a 256-byte comparison.
A separate run on the same stock page before adding support for a
shared step constant also met the budget in all nine cases. Its largest
regression was 3.28% for the same comparison.

## Emitted code

The [encoder](../../src/sys/compiler/arm64.g) repeats the length test
at the bottom of the loop after the incoming values have moved into
place. Equal bytes fall through to the increment. A mismatch branches
to the original comparison result. For a single invariant byte store,
the encoder checks that at least eight bytes remain, writes eight
individual bytes and leaves the tail to the scalar loop. No access
requires wider alignment. The C control has 192 code bytes. Pass 4
grew from 148 to 208 code bytes. All three leaves still fit in one
4 KiB page with no calls or spills.

SHA-256 over the Mac artifact including the 67-byte descriptor.

| Page | Digest |
|---|---|
| C control | `1f9844d296cb023e335083981dae43540588866e04d4fa22c385c504c4501164` |
| G before | `85137142ab6cef60461ab3e8d4717a29545fa8f2189a94a21eb64454af10a04f` |
| G after | `7da68213aecf9238a762296f802d5011cc77940a8cabdd4c79aa801ce8765ab8` |
