# 2026-12-12, K4 replicator in G, time to converge and cost

Apple M5 Max (Mac17,7), macOS 27.2 build 26B123, 16 KiB host
pages. Two offscreen Virtualization.framework guests, Linux 7.3.3,
4 KiB pages, four CPUs and 2 GiB each. EL0 cells, no nesting. The
Mac was shared. All times below are wall time.

## Method

Compare the C cell from the parent of this change with
`sys.replicator.main` on the same image, gateway, init, journal and
storage engines. The C binary was byte-identical to the one saved
before the filesystem merge. Both builds used the Makefile defaults.
Run the four clean boots of [tests/kvr.py](../../tests/kvr.py) five
times per implementation. Alternate C/G and G/C order, starting with
C. For C, substitute the saved binary for the replicator argument only.

Each run starts with two new sparse 2 GiB stores. Each peer commits
1,000 rows, then 10 on the next boot, then 1,000 and 10 again. On the
first two boots the writer exits before the link opens. On the last
two the owner applies the winners. Time starts with both peer sockets
connected and ends at the last forwarded byte, including hints and
turns in both directions. The relay requires matching nonzero OVER
counts and no partial frames. After 400 ms of settling, the next
second measures idle traffic. Neither interval counts toward elapsed
time. The total useful rows divided by that time gives aggregate
throughput. Fresh identities and tree shapes change the diff size.
The small sample and overlapping ranges limit speed comparisons.

## End to end

Times are medians in ms (range), five runs per row and implementation.
Rows/s counts both directions. Wire bytes are median totals including
control frames and both directions.

| Rows each way | C time | G time | C rows/s | G rows/s | C bytes | G bytes |
|---|---:|---:|---:|---:|---:|---:|
| Direct 1,000 | 46.06 (37.69–47.74) | 46.02 (39.40–48.80) | 43,422 | 43,459 | 197,635 | 198,169 |
| Direct 10 | 10.00 (7.86–12.37) | 11.71 (10.09–15.23) | 2,000 | 1,708 | 21,252 | 19,793 |
| Live 1,000 | 56.62 (49.56–72.22) | 59.52 (52.70–64.09) | 35,323 | 33,602 | 210,902 | 206,678 |
| Live 10 | 18.25 (16.22–19.24) | 16.35 (14.10–21.65) | 1,096 | 1,223 | 19,371 | 18,608 |

All 40 idle intervals saw zero bytes. A turn with no work ends with one
8-byte OVER per direction. No timer starts a new raw round.

After settling, `garden cells` showed 9.0 MiB held per C replicator
and 7.0 MiB per G replicator for direct pulls, 11.0 and 9.0 MiB
respectively for live pulls. This is a per-cell charge at rest. It excludes
peak memory or host RSS. Raw binary sizes were 76,512 bytes for C and
132,084 for the timed G build (+55,572 bytes, 72.6%). Both binaries
included account mode. These timing runs used the raw peer port on the
G binary at `b2661f74`. The subsequent account reader and ACK fix
increased the G binary to 132,436 bytes (+55,924 bytes, 73.1% over C).
The raw path is unchanged.

## Individual pulls

Medians of the ten nonempty pulls per row, five boots in both directions.
Time runs from OPEN to commit or last owner ACK. Each incoming engine
frame answers a request on this workload. Counts exclude the K4 control
exchange, outgoing BYE and empty catch-up pulls.

| Rows | C frames | G frames | C bytes | G bytes | C ms | G ms |
|---|---:|---:|---:|---:|---:|---:|
| Direct 1,000 | 35 | 39 | 96,975 | 97,068 | 20.12 | 19.81 |
| Direct 10 | 6 | 6 | 8,260 | 9,135.5 | 4.08 | 4.31 |
| Live 1,000 | 39.5 | 41.5 | 103,948.5 | 103,823 | 25.06 | 27.24 |
| Live 10 | 6.5 | 5.5 | 7,106.5 | 7,788.5 | 4.27 | 4.02 |

## Committed snapshots

One `revision` / `revreader` run per image. In microseconds, the
one-block map under the writer’s handle, shared and from disk took
63 / 4 / 76 before and 69 / 3 / 76 after. For 32 blocks the corresponding
times were 1,413 / 40 / 1,715 and 1,535 / 36 / 1,641. Mean commit call to
REVISION over the nine timed deliveries was 4,286 µs before and 3,518 µs
after. These tests exercise the unchanged underlying mapping path without
a replicator cell.

## Restart with a live peer

A temporary copy of `tests/journal.c` printed `cell_time() / 1000`
after the commit returned and on receipt of the sync notice. After
initial convergence, keep the relay open, stop the first journal,
wait for its exit notice and 200 ms, then load it again. The newly
committed row reached the running journal in 8.674 ms for C
(4.646–8.808) and 9.516 ms for G (4.636–9.572), medians of three
alternating runs. This measures the interval after restart and excludes
the time to restart the owner.
