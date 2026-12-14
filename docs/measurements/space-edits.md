# 2026-12-13, Space-owned edits, pressure and publication

Shared Apple M5 Max, macOS 27.2, 16 KiB host pages, Virtualization.framework,
Garden Linux 7.3.3 with 4 KiB pages, four vCPUs, EL0 without nesting.
Fresh incognito 1 TiB device with 8 GiB initially formatted. The guest
had 2,048 MiB unless specified. All timed boots completed.

## Hello

Five alternating pairs of main at `b9ca2cf2` and step 5, main first.
Same kernel, runner and byte-identical [hello](../../tests/hello.c).
One million synchronous NOPs and one million batched, 1,000 per doorbell.

| Image | Synchronous ns | Median ns | Batched ns | Median ns |
|---|---|---:|---|---:|
| Main | 1310, 1303, 1242, 1347, 1304 | 1304 | 6, 6, 6, 7, 7 | 6 |
| Space edits | 1364, 1283, 1268, 1282, 1270 | 1282 | 7, 7, 7, 7, 6 | 7 |

The ranges overlap. Hello backs one 4 KiB page of descriptors on both images.

## Pressure

Run [spacedirt](../../tests/spacedirt.c) twice on the same boot.
One writer fills blocks 1 through 1,023 alongside the shared coordination
block. Its peer times synchronous NOPs during the final 511 stores.
After the refusal and rewrite checks, the peer pins the committed block
zero, signals the writer and measures intervals between completed NOPs
until REVISION. The first interval starts at the signal. Intervals include
polling and scheduling. Bedrock separately times fills and publication
under its lock, including verification.

| Guest MiB | Huge units | Evictions | Longest fill µs | Peer NOPs | Longest NOP µs | NOPs to REVISION | Longest interval µs | Publication µs |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 2048 | 512 | 2049 | 4627 | 734 | 4177 | 3 | 77735 | 77635 |
| 2048 | 512 | 2049 | 3923 | 517 | 6461 | 2 | 78325 | 78262 |
| 2048 | 512 | 2049 | 3968 | 174 | 13064 | 2 | 66546 | 66489 |
| 8192 | 1920 | 0 | 1522 | 290 | 30974 | 2 | 332331 | 332259 |

For context one 2 GiB main boot of the [four-writer test](publication.md)
had 2,049 evictions, 217 NOPs during 256 stores (longest 5,866 µs),
two NOPs to REVISION (longest interval 73,785 µs) and 73,737 µs under
lock for publication. The writers and sampling periods changed. The
resident run leaves more work for publication. Peers can still wait for
the entire publication.

The three 2 GiB runs wrote 1,026 data pages and 2,082 node pages each,
including the separate one-block commit and the rewrite. The resident
run wrote 1,025 and 2,080. All ended with 2,093,775 free pages and no
temporary or promised pages.

## Metadata

AArch64 Clang sizes in bytes. The [Space pool tables](dirty-pool.md#bookkeeping)
remain 60 KiB for 1,024 units and commit scratch remains 24 KiB.

| Structure | Main | Space edits |
|---|---:|---:|
| Per-slot share | 72 | 64 |
| Per-Space store state | 136 | 136 |
| Pending replacement | 208 | 200 |

The old arena reserved 13 GiB of virtual address space on this device.
The [new arena](../../bedrock/store.c) reserves up to 1% of available
memory at store open, rounded down to whole pages. A decoded node costs
20 KiB per 2 MiB frame, a similar ratio. The three 2 GiB runs allowed
91,361–91,443 entries (about 17.4 MiB). The 8 GiB run allowed 401,489.
All four reached 1,026 entries and backed 204 KiB, against 212 KiB
for the four writers on main. Backing stays available for reuse.

A fresh write reserves 517 pages of credit and two seven-page node
ranges, plus shared path and record reservations. A private leaf can
give back unused storage, even all data pages for unchanged contents.
The device cap of one descriptor per 4 KiB page keeps metadata below
5% of device size even then. A 256 MiB device caps the arena at 65,536
entries (12.5 MiB) before applying the memory limit.

In one [mixed run](../../tests/dirty.c), 320 small and 600 huge edits
plus the runtime reached 921 descriptors, 180 KiB backed and 266
evictions. [Hoard and tidy](../../tests/hoard.c) reached 674 descriptors,
132 KiB backed, 1,406 evictions and 1,282 edits abandoned at last close.
