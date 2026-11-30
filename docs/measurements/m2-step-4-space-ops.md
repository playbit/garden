# 2026-11-06, M2 step 4, the space ops

On the [dirty-log setup](m2-step-3-dirty-log.md), `apps/space` drove
`SPACE_CREATE`, `SPACE_OPEN`, `SPACE_MAP`, `SPACE_GROW` and `COMMIT` through
the raw ring. The runtime did not yet map or write blocks. The build included
windows, the block pool, unmapping at `CAP_DROP`, image-keyed heaps and
`fork=`.

| Run | Result |
|---|---|
| `apps/space` on three boots | ok each time; the store line goes from 0 spaces at generation 1 to 2 at 2 and 3 at 3: the heap and one space per boot come back |
| `apps/space` with `fork=0` | the heap forked under a new id, printed; ok |
| `apps/space`'s run | 35 exits, 18 to 33 ms wall, 37 RAM pages dirty |
| `apps/hello` alone | 30,866 ns per sync round trip, 33 ns batched: unchanged |
| `apps/ping` with `apps/pong` | 126,349 ns per round trip (123 in step 3) |
| `apps/memory`, `apps/channel` with `apps/wait`, `apps/readonly` | unchanged |

The only size change was `sv`, from 28,840 to 41,024 bytes. Flushing table-only
changes increments the generation. An earlier flush left both superblocks at
generation 1 and reopened the old table.
