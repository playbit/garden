# 2026-12-22, G compiler on both target profiles, peak memory

Stock stage three from `9cc42f0d4` compiled each frozen source closure
once per profile. Each request ran in a fresh compiler cell in its own
non-nested Linux 7.3.3 VM with four CPUs, 2 GiB and 4 KiB pages. The
host was an Apple M5 Max running macOS 27.2 with 16 KiB pages. The
corpus was freezing web programs and the Chromium test overlapped
the first samples. All six samples completed. There is no
spread estimate for a single sample.

| Source root | Mac output bytes | Mac peak KiB | Web output bytes | Web peak KiB |
|---|---:|---:|---:|---:|
| `tests.compiler.scan.main` | 2,030,432 | 100,612 | 2,030,432 | 100,612 |
| `sys.home.main` | 2,113,472 | 95,164 | 2,113,456 | 95,208 |
| `sys.home.drawings.main` | 2,258,528 | 121,884 | 2,258,528 | 121,888 |

Both columns measure the Mac compiler cell. Only the output target,
runtime page and support objects vary. Equal lengths include different
ISA descriptors. The Mac compiler reproduced its own SHA-256
`4276e82bdd6296c7cff4580494d54e05a257d4c62e3fb82d5be0f78efa53b7b9`.

Use the [source rebuild](../running.md#native-g-compiler) and the
single-request method in [applications.py](../../tests/compiler/applications.py).
For each root pass `entry.application` the inputs from `_build/native`,
then `_build/web/native`. Run stock3 on `bootstrap.image()` in batch
mode with one exchange per VM. Record the reply length and the first
child's [peak resident set](../../tests/compiler/rss.c) at exit.
This includes the compiler and its input and output buffers. The
[prebuilt support inventory](native-source.md#rebuild-trace) still
applies to both targets.
