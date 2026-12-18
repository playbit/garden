# 2026-12-18, native select, unattended Sketch launches

[M14, native program execution](../native_compiler_plan.md) ·
[M4, frame delivery](../m4.md#8-frame-delivery)

## First visible canvas

Use main at `8ea7a7cb` and change only the native coroutine support
linked into Home. Keep Gateway, GPU and Sketch byte-identical. Build
with `gmake` and use the native compiler cell and
[flat linker](../../tests/compiler/linker.py) on the four
[desktop entries](../../tests/compiler/desktop_case.py). Use the host
exporter's `--program` output and the Mac `linker-input` objects,
support and runtime page. The results below use uninstrumented binaries.

For each launch use a fresh [test instance](../../tests/source-runtime.py)
with a 512 MiB sparse disk. Boot offscreen at 1280 × 800 with network
and service disabled, Home 0, Gateway 1, Source 2 and GPU 3. Use
`_build/apps/source.bin`. On seeing `home: on screen`, push the binary
and start its hash as `sketch client`. Send no input. Record the CLI's
two-second first-frame result. Check the tree for that cell's visible
512 × 512 image box for up to five more seconds, about 150 ms between
reads. Capture the pixels on misses. Start no replacement trial.

| Home | Launches | CLI missed deadline | Still missing full canvas |
|---|---:|---:|---:|
| C backend, main | 300 | 2 | 0 |
| Native, main | 300 | 4 | 3 |
| Native, fixed | 300 | 0 | 0 |
| Native, main, alternating | 100 | 0 | 0 |
| Native, fixed, alternating | 100 | 0 | 0 |

The first series ran under changing load with up to three concurrent
boots per series and other work on the Mac. The second ran one pair
at a time, reversing order each pair. The counts include late successes.
They cannot rule out rare failures.

The three persistent misses had a clipped Sketch layout in the captured
pixels. A separate diagnostic run also caught the complete canvas in
submitted frame 5 with the inspector still publishing frame 4. Both
outcomes depend on consuming the Display event. That event lets Home
publish the tree and acknowledge the scene, which lets Sketch use a
new window size. The [regression](../../tests/compiler/select_frame.c)
delivers the event while a later receive is being checked.

## Hello control

The [usual M5 Max Garden VM](README.md#the-usual-machine), macOS 27.2
(26B123), 16 KiB Mac pages, Linux 7.3.3 with 4 KiB pages, four vCPUs,
2 GiB, EL0 without nesting. The C Hello binary and image do not link
the experimental native scheduler. One boot before and two after with
`./run.sh _build/tests/hello.bin` measured 1,502 then 5,451 and 2,219
ns per synchronous NOP, 8 then 7 and 10 ns per batched NOP. Concurrent
VM load varied. These are smoke checks only.
