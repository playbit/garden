# 2026-12-17, native compiler runtime control

[N0](../native_compiler_plan.md#n0-give-the-g-compiler-the-actual-runtime-bodies)
uses a host build of the three G runtime functions as the control. Apple
M5 Max, macOS 27.2 (26B123), arm64, 16 KiB host pages, Homebrew Clang
23.1.5, macOS cell target. Each tree contains just `sys/runtime.g`.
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
return checks. Rotate the five executables each round. Discard the
first round and keep ten. These timings measure the native variants
on the host. Guest timings and the C control are outside this comparison.

Each column adds one pass to the previous column. Sizes exclude
the descriptor. The first two pages are byte-identical, so differences
between those timings give an indication of noise.

| Export | Bytes/call | Baseline | Simplify | Number | Prove | Select |
|---|---:|---:|---:|---:|---:|---:|
| Code bytes | | 464 | 464 | 456 | 228 | 148 |
| memcmp | 16 | 5.64 (5.49–5.80) | 5.77 (5.45–6.04) | 5.83 (5.67–6.01) | 3.09 (2.98–3.30) | 2.68 (2.24–2.85) |
| memcmp | 256 | 5.32 (5.12–5.59) | 5.37 (4.75–5.59) | 5.40 (5.00–5.60) | 2.97 (2.75–3.25) | 2.66 (2.52–2.83) |
| memcmp | 4096 | 5.14 (4.64–5.55) | 5.17 (4.66–5.35) | 5.06 (4.69–5.31) | 2.54 (2.42–2.91) | 2.51 (2.40–2.64) |
| memcpy | 16 | 4.53 (4.20–4.66) | 4.54 (4.40–4.74) | 4.45 (4.17–4.92) | 2.03 (1.87–2.29) | 1.92 (1.80–2.01) |
| memcpy | 256 | 4.44 (3.81–4.59) | 4.12 (3.81–4.35) | 4.33 (3.65–4.74) | 1.99 (1.79–2.58) | 1.66 (1.52–1.75) |
| memcpy | 4096 | 4.09 (3.88–4.58) | 4.04 (3.47–4.53) | 4.11 (3.61–4.50) | 1.82 (1.62–2.03) | 1.51 (1.36–1.60) |
| memset | 16 | 3.80 (3.47–4.03) | 3.70 (3.42–4.14) | 3.82 (3.45–4.19) | 1.94 (1.79–2.10) | 1.92 (1.74–2.06) |
| memset | 256 | 3.62 (3.31–3.73) | 3.57 (3.42–3.77) | 3.61 (3.31–4.01) | 1.93 (1.76–2.11) | 1.60 (1.52–1.72) |
| memset | 4096 | 3.54 (3.25–4.04) | 3.51 (3.26–4.49) | 3.63 (3.32–3.90) | 1.76 (1.41–2.31) | 1.43 (1.39–1.55) |

The final copy loop tests `x3` against `x2` before the indexed
`ldrb` and `strb`, then adds one and jumps back. The same count
bounds both views. Starting at zero and advancing only below that
count makes the increment representable. Compare keeps its mismatch
and ordering branches. Fill narrows the byte once before the loop.
All three keep their exits and need no per-byte trap, spill or call.
