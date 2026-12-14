# 2026-12-13, dirty pool selection and peer delay

Apple M5 Max, macOS 27.2, 16 KiB host pages, Virtualization.framework,
Garden Linux 7.3.3 with 4 KiB pages, EL0 cells without nesting. Four
vCPUs on the shared Mac, headless, incognito, 2,048 MiB unless specified.

## Paired boots

Five alternating pairs of [hello](../../tests/hello.c) used the same
runner, kernel and guest test binary. Each pair booted the saved
initramfs of `a527cabc` followed by the image with separate dirty and
reloadable queues. Each boot measured one million synchronous NOPs
and one million batched NOPs in batches of 1,000. All ten completed.

| ns per NOP | Before | After |
|---|---|---|
| Synchronous | 1111, 1110, 1164, 1104, 1100 | 1118, 1112, 1189, 1133, 1116 |
| Batched | 5, 5, 6, 5, 5 | 5, 5, 5, 5, 5 |
| Median synchronous / batched | 1110 / 5 | 1118 / 5 |

## Dirty pressure

Four [spacedirt](../../tests/spacedirt.c) cells, one shared Space. The
first writer timed synchronous NOPs during the third writer's turn.
At 2,048 MiB the first two writers have already dirtied all 512 huge
frames. Each of the next 256 stores needs a spill. At 8,192 MiB the
same writes fit in memory. Each row is a completed boot.

| Guest MiB | Peer NOPs | Longest peer NOP µs | Longest fill µs | Longest publication µs |
|---:|---:|---:|---:|---:|
| 2048 | 74 | 13023 | 1015 | 58288 |
| 2048 | 94 | 10006 | 979 | 59324 |
| 2048 | 150 | 10599 | 1208 | 60376 |
| 8192 | 229 | 21217 | 1420 | 169174 |

The peer clock includes scheduling and waiting for the lock. It can
span multiple fills. Bedrock times successful [window fills and
publication](../../bedrock/space.c) under the lock over the whole
run. Publication starts at grant closure and ends after revision
notifications. It includes private leaf verification, excludes the
sync wait, and happens after the peer timing ends. These observed
maxima give no upper bound on future stalls.

## Bookkeeping

Queue membership now encodes whether the frame needs staging. The
unit record shrinks from 52 to 48 bytes. At 1,024 units the table
uses 48 KiB of records, 8 KiB for lookup and 128 bytes for the free
map, rounded to 60 KiB from the [previous 64 KiB](live-writes.md#bookkeeping).
Two additional queue heads cost 24 static bytes and the publication
timer adds eight. The commit array and edit arena are unchanged.
