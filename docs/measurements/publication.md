# 2026-12-13, publication and sibling progress at the commit limit

Apple M5 Max, macOS 27.2, 16 KiB host pages, Virtualization.framework,
Garden Linux 7.3.3 with 4 KiB pages, four vCPUs, EL0 without nesting.
Four [spacedirt](../../tests/spacedirt.c) cells per fresh incognito
boot. The Mac was shared and other guest tests ran concurrently.

The first writer times synchronous NOPs during the third writer's
256 stores, as in the [earlier spill test](dirty-pool.md).
The second writer takes a snapshot of block zero after all 1,024 dirty
blocks have been checked. It signals the committer, makes synchronous
NOPs and polls for REVISION. It checks the old and live ticket counts
again on receipt. The first interval starts at the signal. Subsequent
intervals run between completed calls and include event polling,
scheduling and lock contention.

| Guest MiB | NOPs during third writer | Longest NOP µs | NOPs to REVISION | Longest interval µs | Longest publication µs |
|---:|---:|---:|---:|---:|---:|
| 2048 | 120 | 25103 | 2 | 91154 | 90924 |
| 2048 | 2226 | 65188 | 7 | 96707 | 96563 |
| 2048 | 574 | 59324 | 2 | 85079 | 84752 |
| 8192 | 1299 | 83357 | 2 | 436643 | 436202 |

[Bedrock](../../bedrock/space.c) separately times successful publication
under the lock from grant closure through revision notification, before
the sync wait. A sibling can make calls between spills. A call that
needs the lock waits during publication. The observer resumed in every
run. The gap alone cannot tell how much of it was spent waiting.

The 512-frame runs each evicted 2,049 units. The 2,048-frame run had
no evictions. Publication verifies and adopts spilled leaves and writes
resident dirty blocks. All four boots checked the committed tags and
ended with 2,093,775 pages free and zero temporary, promised or pending
release pages. These are observed maxima. The 1,024-block limit bounds
the number of blocks, with no guaranteed elapsed time or sibling latency.
