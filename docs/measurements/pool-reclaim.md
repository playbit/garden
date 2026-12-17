# 2026-12-17, starting cells after a large Space read

The baseline is Garden `c65c519d`. The second build adds [block pool
reclamation](../revisions.md#3-the-commit) on the slow path of memory
admission. Both ran on the same shared Apple M4 Pro, macOS 27.2 with
16 KiB pages, Garden Linux 7.3.3 with 4 KiB pages, four vCPUs, 2 GiB
guest RAM and EL0 cells without nesting. Each run used an incognito
store. A file transfer continued during the measurements.

## Memory after a scan

A test cell created a Space of 520 blocks, mapped it, wrote 42 at
the start of block 1 and committed synchronously. It checked the
first byte of each block from 2 through 519 for zero, then asked
for one 800 MiB Memory object. The request fits the slot's share.
On success it dropped the object, checked the 42 and checked the
zero bytes again through the original mapping.

Across six alternating pairs the baseline refused the allocation
six times. The second build admitted it and reloaded the correct
bytes six times. Each cell issued a single allocation request.

## Doorbell control

Each build ran `./run.sh incognito=1 _build/tests/hello.bin` before
each of its six memory tests. Each boot timed one million synchronous
NOPs and one million batched NOPs in groups of 1,000, with the clock
cross-check. All twelve boots completed. Times are median and range
in nanoseconds per operation.

| Operation | Baseline | With reclamation |
|---|---:|---:|
| Synchronous | 1,027 (1,024–1,029) | 1,029 (1,028–1,030) |
| Batched | 5 (5–5) | 5 (5–5) |

Hello exercises the ordinary path. These timings do not bound the
time spent reclaiming memory under pressure.
