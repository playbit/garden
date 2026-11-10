# 2026-11-06, M2 step 4, the space ops

`SPACE_CREATE`, `SPACE_OPEN`, `SPACE_MAP`, `SPACE_GROW` and `COMMIT` in
`sv` (sv/space.c, the store's spaces and transactions in sv/store.c),
the block pool, every cell's windows, `CAP_DROP` unmapping, the heap
keyed by the image and `fork=` (docs/m2.md 8, step 4). Same machine and
image as M2 step 3. Nothing writes a block yet, since the runtime maps
nothing before step 5; `apps/space` drives the ops through the raw ring.

| Run | Result |
|---|---|
| `apps/space` on three boots | ok each time; the store line goes from 0 spaces at generation 1 to 2 at 2 and 3 at 3: the heap and one space per boot come back |
| `apps/space` with `fork=0` | the heap forked under a new id, printed; ok |
| `apps/space`'s run | 35 exits, 18 to 33 ms wall, 37 RAM pages dirty |
| `apps/hello` alone | 30,866 ns per sync round trip, 33 ns batched: unchanged |
| `apps/ping` with `apps/pong` | 126,349 ns per round trip (123 in step 3) |
| `apps/memory`, `apps/channel` with `apps/wait`, `apps/readonly` | unchanged |

The one number that moved is `sv`'s size, 28,840 to 41,024 bytes. The
first version of the flush kept the superblock's generation unless a
transaction had bumped it, and a boot after a run that only created
spaces found two superblocks at generation 1 and took A, the old table:
a flush of table changes now takes a generation of its own
(docs/store.md, "Writing").
