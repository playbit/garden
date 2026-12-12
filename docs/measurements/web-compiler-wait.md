# 2026-12-11, waits for compiler replies, cold Hello in Chromium

Source polled `CLOCK` during Clang's run, and init polled a `NOP` while
waiting for Source to publish the result. Both cells now use timed `WAIT`
when their completion queues are empty, with build deadlines on the
supervisor's monotonic clock. The reply and cache protocols still run
through the [private compiler endpoint](../source-build.md#the-private-compiler-endpoint).

## Method

Apple M5 Max, macOS 27.2, Darwin 27.2.0, 16 KiB host pages.
Headless Chromium 149.0.7827.55 on the Mac, with no nested VM in the
measured path. Each fresh tab ran one emulated AArch64 CPU and
2,048 MiB of memory with an empty store. The Garden base was `62125495`
with the optional [browser compiler image](../web.md#compiling-in-the-browser).
The pinned kernel was Linux 7.3.4+ on unkernel `a406e9d`. The upstream
comparison used Linux 7.3.8+ on `60e46a0`, rebuilt with Garden's shmem
and fault-syndrome changes in a separate checkout.

The [browser test](../../tests/web-compiler.mjs) imports Hello and its
dependencies, times the Source request through receipt of the binary,
and starts that program by hash. Timing uses Chromium's
`performance.now()`. Each successful run recorded one Clang process,
one LLD process, the greeting, and a zero exit status. The pairs
alternated images or kernel versions in the same sitting.

## Unprofiled runs

| Build | Cold request in seconds | Flat binary |
|---|---:|---:|
| Pinned unkernel, both cells poll | 20.91, 21.50 | 56,068 bytes |
| Pinned unkernel, Source waits | 14.24, 14.13 | 56,068 bytes |
| Pinned unkernel, both cells wait | 6.16, 6.38 | 56,068 bytes |
| Upstream unkernel, both cells wait | 6.29, 6.19 | 56,068 bytes |
| Pinned unkernel, both cells wait, `-O0` for emitted C | 2.62 | 74,052 bytes |
| Pinned unkernel, both cells wait, PR 206's compiler | 10.65, 11.06 | 56,068 bytes |

For the last row, the [PR 206](https://github.com/playbit/garden/pull/206)
LLVM helper was linked from the PR's `-Oz` and full-LTO libraries with
the web `-O2` cell recipe. The image kept the browser compiler service
and the same runtime objects. The stripped helper fell from 60.4 to
33.2 MiB, and the uncompressed image from 147.4 to 120.3 MiB.

A direct cold start by program hash on the pinned kernel took 5.57 s
and ran Hello successfully. The prebuilt C Hello also passed before and
after the change. Its supervisor clock reported 6,468 and 6,413 ms for
the million synchronous NOPs, and 101 and 103 ms for the million
batched NOPs, one boot per build.

## Profiles

In a separate instrumented run, the baseline build took 29.02 s.
Clang's phase accounted for 28.78 s, and LLD took 0.10 s. The host
JIT's synchronous WebAssembly module compilation and instantiation
accounted for 0.27 s. Garden's supervisor accounted for 1,400 of
2,864 guest instruction samples, mostly in delivery and doorbell
handling. The compiler and linker accounted for 1,252 samples.

With both waits, the instrumented build took 5.57 s. The supervisor
accounted for 4 of 1,270 guest instruction samples, and the compiler
and linker accounted for 1,237. Clang took 5.49 s, LLD took 0.02 s,
and the host's synchronous JIT work accounted for 0.15 s.
