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
