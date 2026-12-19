# 2026-12-18, WebGPU batch encoding, executable bytes and commands per second

[Smaller native functions](../native_compiler_plan.md#smaller-native-functions) ·
[Original census](native-returns.md#where-the-native-instructions-go)

Home and the compositor each save **11,056 bytes** in a native flat
executable. Each still has 45 typed [stores](../../src/std/wgpu.g).
Their `put` bodies shrink from 24,432 to 13,640 instruction bytes.
`text` drops from 632 to 344, `advance` costs 260 once and
`createpipelinelayout` saves 252. That removes 11,072 instruction
bytes. Each file uses two fewer complete 4 KiB RX pages. No measured
program changes its declared count of 2 MiB blocks.

## Linked programs

All values are bytes, before → after. Count live app instructions and
the entire flat file as in the [size study](native-returns.md#counting).
The C column includes the generated runtime and coroutine bodies.
In C Home, `co_own` grew by 1,580 bytes. The whole file grew by 1,232
(0.06%). The GPU relay never reaches the client encoder.

| Program | Native app text | Native file | Saved | C app text | C file |
|---|---:|---:|---:|---:|---:|
| `sys.home` | 1,589,340 → 1,578,268 | 1,973,904 → 1,962,848 | 11,056 | 1,828,592 → 1,829,952 | 2,154,860 → 2,156,092 |
| `sys.compositor` | 702,268 → 691,196 | 888,848 → 877,792 | 11,056 | 760,568 → 760,288 | 899,780 → 899,412 |
| `tests.wgpu_test` | 98,360 → 87,528 | 215,280 → 204,464 | 10,816 | 124,412 → 124,208 | 190,068 → 189,796 |
| `tests.wgpu_bench` | 50,708 → 47,136 | 159,632 → 156,064 | 3,568 | 81,104 → 81,076 | 140,740 → 140,724 |
| `tests.scene_pixels` | 447,484 → 436,892 | 607,264 → 596,672 | 10,592 | 876,688 → 876,436 | 1,007,884 → 1,007,516 |
| `tests.gpu_share` | 75,052 → 70,040 | 196,896 → 191,904 | 4,992 | 124,164 → 124,116 | 194,516 → 194,484 |
| `sys.gpu` | 40,284 | 146,560 | 0 | 49,812 | 103,524 |

An alternative advanced a local byte index until its low three bits
were zero. It used 12 more native instruction bytes and grew C Home by
8,144 bytes and C `wgpu_test` by 8,608 over baseline. Keep the shorter
loop using the existing `pad8`.

## Command encoding

Time only appends in a disposable G client with the guest counter.
Use a local `Gpu` with empty channels and views and no connection.
Start each batch at `len = 0`. Each round checks the final length and
samples one byte. Hash the last complete batch outside the timer and
compare the sample sum and hash between builds.

- **Draw** repeats set pipeline, set bind group, set vertex buffer and
  draw 4,096 times. Count four commands per group, 512 KiB per batch.
- **Submit** encodes 16,384 queue submits with one four-byte ID apiece
  and four padding bytes, 512 KiB total.
- **Shader** encodes 8,192 shader modules from `fn main() {}` with
  three typed records, a 12-byte string and four padding bytes each,
  704 KiB total. No shader is compiled.

Use 16 warm-up rounds per workload then 1,024 timed rounds, in that
order, in a fresh incognito VM. Discard one warm-up pair per backend.
Alternate the leading backend each pair and reverse the build order
every two pairs. The table gives medians (minimum–maximum) over 12
pairs per backend. Rates are millions of commands per second at the
median time. The last column gives the median within-pair change in
time per command. Exclude an exploratory run during builds.

| Backend | Workload | Before ns/cmd | After ns/cmd | M cmd/s | Paired time |
|---|---|---:|---:|---:|---:|
| Native | Draw | 19.36 (17.63–37.47) | 19.73 (18.68–37.64) | 51.65 → 50.68 | −0.9% |
| Native | Submit | 23.59 (21.74–53.97) | 24.25 (23.42–55.39) | 42.39 → 41.23 | +2.2% |
| Native | Shader | 87.89 (81.15–124.25) | 84.78 (81.28–194.17) | 11.38 → 11.80 | −3.1% |
| C | Draw | 4.82 (3.97–7.20) | 4.73 (4.42–4.87) | 207.51 → 211.39 | −1.5% |
| C | Submit | 9.58 (8.43–10.80) | 9.07 (8.41–20.34) | 104.37 → 110.26 | −2.8% |
| C | Shader | 29.66 (27.76–34.15) | 29.08 (26.63–36.14) | 33.72 → 34.38 | −2.0% |

As a cross-check, put both libraries in separate namespaces in one
program per backend. Alternate which goes first and rotate workloads.
After two warm-up pairs, 32 pairs of 64 rounds gave median paired time
changes of +1.3%, +1.7%, +0.9% in native and −2.7%, −1.2%, −1.8% in C,
in table order. Individual pairs varied widely (−52% to +59% native,
−76% to +134% C). Neither comparison shows a material median slowdown.
A small native cost is possible. These timings exclude flush, queue
waits and GPU execution.

## Setup

Use the [usual M5 Max Garden VM](README.md#the-usual-machine), EL0,
macOS 27.2 (26B123), Linux 7.3.3, 16 KiB Mac and 4 KiB guest pages,
no nesting, Homebrew LLVM 23.1.5 and the ordinary `-O2` flags. Compare
`89ae5903` with just the three G files changed. Build with `gmake`.
Use the [size driver's](../../tools/executable-pages/size/run.py)
`prepare` and `collect` logic with the table's roots plus `.main`,
one stock `test.session` per tree and no compiler prototype. Check the
instance export against the stock export, each native link against LLD
and the program trailer against C. Use
[`account` and `functions`](../../tools/executable-pages/size/census.py)
on the maps and objects. The C files matched the production rebuild.
