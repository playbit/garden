# 2026-12-11, wait for new CQ entries, cold Hello in Chromium

An ordinary timed `WAIT` wakes for an unread completion. Init and Source
could leave unrelated entries queued while waiting for a build, then scan
those entries repeatedly until the wanted reply appeared. Waiting for the
CQ head to change lets the supervisor park the cell while those entries
remain unread. [Waiting and waking](../m3.md#2-waiting-and-waking)

## Method

Apple M5 Max, macOS 27.2, Darwin 27.2.0, 16 KiB host pages. Headless
Chromium 149.0.7827.55, unkernel `a406e9d` and Linux 7.3.4+. Each tab
used one emulated AArch64 CPU, 2,048 MiB of guest RAM and an empty store,
with no nested VM. Both builds used Garden `62125495` and the same LLVM
build in the optional web compiler image. The baseline already used timed
waits for an empty CQ.

The [Chromium compiler test](../../tests/web-compiler.mjs) imports Hello,
times the build request through receipt of the binary, and starts it by
hash. Test-only Init and Source binaries each sent two marker messages to
their own unrelated Channel and left them in the CQ before scanning for
the build reply. They counted passes through the scan and checked both
markers for order and payload after the reply. Init's test hook deferred
the markers through its scan. Source's normal scan already skipped them.

## Cold build with queued messages

| Build | Init scan passes | Source scan passes | Cold request |
|---|---:|---:|---:|
| Baseline, with the host build running | 743,200 | 732,051 | 28.80 s |
| Baseline, after the host build | 711,333 | 704,970 | 20.43 s |
| Wait for new entries, after the host build | 2 | 20 | 5.99 s |

Every run preserved both markers in both cells and ran the 56,068-byte
Hello binary to exit 0. The patched image without the markers built
Hello in 5.66 s and ran it to exit 0.

The [host ring test](../../bedrock/test/ring_test.c) checks that the supervisor
parks with old entries queued, wakes on a new entry even when the CQ head
wraps, returns immediately if the entry already arrived, wakes at the
deadline without an arrival, and returns `SYS_E_FULL` if the unchanged
queue has no room.

## Prebuilt Hello

Three fresh boots per image ran `tests/hello` directly in Chromium, with
the images alternating within each pair. Times in ms for one million
operations are from the guest supervisor's `CLOCK`.

| Image | Synchronous NOPs | Batched NOPs |
|---|---:|---:|
| Baseline | 6,779, 8,146, 6,843 | 110, 111, 107 |
| Wait for new entries | 7,558, 9,529, 6,989 | 108, 148, 115 |

The guest architectural counter reported 759–760 ms for the synchronous
loop and 137 ms for the batched loop across the six boots. All six exited
successfully. The Chromium run of `tests/waituntil` also passed and
reported its expected deadlock with the paused sleeper.

### Mac Virtualization.framework

The same M5 Max ran `./run.sh incognito=1 _build/tests/hello.bin`
with native AArch64 cells, Garden Linux 7.3.3, four vCPUs, 2,048 MiB of
guest RAM, and no nesting. Both images used the same kernel and runner.
The baseline was Garden `3f70a315`. Each image booted twice, with the
order reversed for the second pair. Times in ms are from `CLOCK` for
one million operations.

| Image | Synchronous NOPs | Batched NOPs |
|---|---:|---:|
| Baseline | 1,142, 1,155 | 5, 6 |
| Wait for new entries | 1,136, 1,142 | 5, 5 |

All four boots printed Hello and exited successfully.
