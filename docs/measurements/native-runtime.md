# 2026-12-17, native compiler runtime control

[N0](../native_compiler_plan.md#n0-give-the-g-compiler-the-actual-runtime-bodies)
uses a host build of the three G runtime functions as the control. Apple
M5 Max, macOS 27.2 (26B123), arm64, 16 KiB host pages, Homebrew Clang
23.1.5, Apple Clang 21.0.0 for the host harness, macOS cell target
with ISA word `0x001097fb`. The N0 control at `759e531d` and the
comparison at `a1b73fe4` produced the same two control artifacts.
Each tree contains just `sys/runtime.g`.
The second replaces the copy with [the shared edit](../../src/tests/compiler/edited.g).
The control artifact includes its 67-byte descriptor.

| Input | Checked bytes | Control bytes | Export ms | Build ms | Peak export RSS, bytes | Peak build RSS, bytes |
|---|---:|---:|---:|---:|---:|---:|
| Stock | 1,032 | 259 | 6.25 (5.7–7.0) | 154.05 (149.4–168.7) | 13,893,632 | 73,203,712 |
| Edited | 1,352 | 291 | 6.25 (6.0–6.7) | 148.7 (144.8–151.9) | 13,893,632 | 73,203,712 |

SHA-256 over the packed outputs, stock then edited.

```text
1f9844d296cb023e335083981dae43540588866e04d4fa22c385c504c4501164
62fc46a780eb35c26279816751b5f4af427fdf987ba587722c17849e8364b7c1
```

Code graph hashes from the second column of
`_build/lang hash _build/native/stock/src sys.runtime.memcpy` and
its counterparts. Only the copy differs in the edited tree.

```text
7495a98d8a0720851a9b5aacbc81ccb0c6982f9ee0932c3360dafca286b0a748  stock memcmp
6ff907ffa5089ef13b737aff3710a84a681557d8ab38a79e37eb7e59a8b4eb51  stock memcpy
04f9f3b6ca89577d4122bb414c3150ac8ff1097b6c7b91886b275391e9418ade  stock memset
95cf362deae732d4873af2348a9e89e8cce920ae0e9d12f97528de50dbeabe5a  edited memcpy
```

After `gmake` and `python3 tests/compiler/test.py`, run the following
pair eleven times for each input. Discard the first pair. The table
reports median and range of elapsed wall time around each command,
including process launch and files, and the highest maximum resident
set reported by Darwin time. Export includes checking and writing both
the checked stream and C. Build includes make, Clang, LLD and objcopy.

```sh
d=_build/native/stock  # then _build/native/edited
/usr/bin/time -l _build/native/export "$d/src" "$d/input" "$d/control.c"
/usr/bin/time -l gmake "$d/control.bin"
```

These measurements exclude VM startup and guest execution. The separate
input test ran on Garden Linux 7.3.3, 4 KiB guest pages, four virtual
CPUs, 2 GiB, no nesting, a disposable disk and no compiler port.

## N4 stock runtime on the same host

After the input test, run `python3 -B tests/compiler/cycles.py`.
The harness checks each page and embeds its instructions verbatim in
a Darwin executable. Each run processes 16 MiB in repeated calls on
hot disjoint buffers. Compare reads equal bytes and fill uses 0x181.
The table shows median cycles per byte (range) from Darwin
`/usr/bin/time -l`, including process startup, the calling loop and
return checks. Reverse the order of the six executables each round.
Discard the first round and keep ten. These host measurements exclude
the VM and compiler. All five native pages still match the bytes measured
at `ae245a34`. This run adds the G-to-C control compiled by Clang.

Each native column adds one pass to the previous column, starting
with the unoptimized baseline. Sizes exclude the descriptor.
The first two native pages are byte-identical, so differences between
those timings give an indication of noise.

| Export | Bytes/call | C control | Baseline | Simplify | Number | Prove | Select |
|---|---:|---:|---:|---:|---:|---:|---:|
| Code bytes | | 192 | 464 | 464 | 456 | 228 | 148 |
| memcmp | 16 | 1.78 (1.72–1.96) | 5.93 (4.96–6.21) | 5.66 (5.38–6.03) | 5.56 (5.23–5.92) | 3.16 (2.99–3.64) | 2.91 (2.05–3.03) |
| memcmp | 256 | 1.90 (1.81–2.02) | 4.97 (4.48–5.67) | 5.37 (4.75–5.52) | 5.41 (4.62–5.68) | 2.83 (2.64–3.34) | 2.68 (2.54–2.75) |
| memcmp | 4096 | 1.68 (1.57–1.76) | 5.18 (4.63–5.54) | 5.20 (4.50–5.56) | 5.08 (4.51–5.40) | 2.68 (2.50–2.92) | 2.59 (2.47–2.66) |
| memcpy | 16 | 1.89 (1.75–1.96) | 4.65 (4.17–4.83) | 4.53 (3.88–4.70) | 4.52 (4.10–4.87) | 2.06 (1.84–2.57) | 1.91 (1.80–1.99) |
| memcpy | 256 | 1.82 (1.54–2.02) | 4.24 (3.51–4.69) | 4.32 (3.50–4.66) | 4.46 (3.53–4.69) | 2.17 (1.77–2.48) | 1.70 (1.66–1.74) |
| memcpy | 4096 | 1.75 (1.50–1.84) | 4.20 (3.84–4.61) | 4.39 (4.01–4.65) | 4.33 (3.49–4.64) | 1.88 (1.45–2.02) | 1.54 (1.47–1.60) |
| memset | 16 | 1.06 (0.90–1.14) | 4.04 (3.71–4.17) | 4.03 (3.56–4.54) | 3.95 (3.27–4.34) | 2.12 (1.77–2.75) | 1.98 (1.89–2.07) |
| memset | 256 | 1.05 (0.90–1.10) | 3.63 (3.28–3.84) | 3.58 (3.09–4.16) | 3.70 (3.50–3.91) | 1.95 (1.80–2.70) | 1.71 (1.51–1.82) |
| memset | 4096 | 1.06 (0.90–1.21) | 3.50 (3.25–4.11) | 3.59 (3.02–4.01) | 3.60 (3.07–4.32) | 1.79 (1.43–1.90) | 1.58 (1.44–1.62) |

The final copy loop tests `x3` against `x2` before the indexed
`ldrb` and `strb`, then adds one and jumps back. The same count
bounds both views. Starting at zero and advancing only below that
count makes the increment representable. Compare keeps its mismatch
and ordering branches. Fill narrows the byte once before the loop.
All three keep their exits and need no per-byte trap, spill or call.

At 4,096 bytes the native copy's median was 1.54 cycles per byte
against 1.75 for the control, with overlapping ranges. Compare and
fill both exceeded the [proposed 10% execution budget](../native_compiler_plan.md#measurements-and-decision-to-switch)
at all three sizes. The control uses post-indexed loads and a countdown
in compare, and unrolls fill four bytes at a time. The native loops
process one byte per iteration. These are candidates for further
measurement before considering a switch.
