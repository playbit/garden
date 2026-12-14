# 2026-12-12, live write eviction, pool cost and hello

[Project §6 item 10](../project.md#6-milestones-after-m0) ·
[Design](../persistent-memory.md) · [Previous pool](persistent-memory.md)

Apple M5 Max, macOS 27.2, 16 KiB host pages, Virtualization.framework,
Garden Linux 7.3.3 with 4 KiB pages, EL0 without nesting, four vCPUs.
The guest had 2,048 MiB unless otherwise specified. Each headless boot
used an incognito copy of the same sparse 1 TiB disk, initially formatted
to 8 GiB. The Mac was shared.

## Paired boots

Five alternating pairs ran [hello](../../tests/hello.c) on the same
runner, kernel and test binary with the saved initramfs from step 3
(`cbd4255f`) first and step 4 second. One million synchronous NOPs
and one million batched NOPs per boot, 1,000 per doorbell. All ten
boots completed. The ranges overlap.

| ns per NOP | Step 3 | Step 4 |
|---|---|---|
| Synchronous | 1207, 1208, 1319, 1547, 1587 | 1187, 1292, 1498, 1590, 1374 |
| Batched | 6, 7, 10, 7, 24 | 7, 7, 8, 7, 7 |
| Median synchronous / batched | 1319 / 7 | 1374 / 7 |

## Bookkeeping

At 1,024 units, [the pool table](../../bedrock/space.c) falls from
68 KiB to 64 KiB. Moving the charged slot out of the unit leaves 52
bytes per unit plus 2,048 four-byte hash entries and 128 free-map
bytes, rounded up to 4 KiB. The bounded commit array grows from 16
to 24 KiB to carry an edit pointer.

[Store state](../../bedrock/store.h) grows from 24 to 136 bytes per
record for the edit list and shared path reservations. Each pending
data block costs 208 bytes in an arena backed a page at a time.
The arena retained 4 KiB after hello and 44 KiB after pressure.

## Four writers

Four [spacedirt](../../tests/spacedirt.c) cells shared a Space.
After filling the 1,024-block transaction they read the tags of
blocks 1 through 1,024 before and after a synchronous commit. Block
1,024 was the refused write. One boot per size on the shared Mac.

| Guest | Huge units | Evictions | Longest fill under lock | Transaction time |
|---|---:|---:|---:|---:|
| 2,048 MiB | 512 | 2,049 | 22,160 µs | 375,286 µs |
| 8,192 MiB | 1,920 | 0 | 100,388 µs | 168,576 µs |

The commit duration comes from Bedrock's transaction line. It
excludes the verification pass before adoption and the wait for sync.
The eviction count includes reloadable blocks during the read passes.
Both boots used 212 KiB of backed edit descriptors and finished with
2,093,775 free pages. Staging moves writes out of the commit interval.
The store totals over both transactions and all spills were identical,
1,025 data pages and 2,080 node pages.
