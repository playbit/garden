# 2026-11-06, M2 step 5, the heap in the high half

`TTBR1_EL1` is on in every cell, the runtime maps the heap at
`SYS_HEAP_VA` before `cell_main` and installs other spaces at slots one
TiB above it (docs/m2.md 4, 8 step 5; cell/mmu.S, cell/heap.c,
cell/mmu_space.c). Same machine and image as M2 step 4. Every cell now
pays one `SPACE_MAP` at init, two when its heap has more than one block,
and the first map of a block in a run reads 2 MiB from the store and
hashes it.

| Run | Result |
|---|---|
| `apps/hello` alone, 3 runs | 29,124, 29,596 and 29,546 ns per sync round trip, 31 to 32 ns batched: within M1's 29 to 34 µs |
| `apps/hello`'s exits and RAM pages | 1,001,034 exits (one more: the heap's map at init); 61 pages dirty (nine more: the five level-2 tables and the slot table, zeroed with `.bss`) |
| `apps/counter` on two boots | `counter: 1`, then `counter: 2`, each boot one transaction of one block, 15 to 28 ms wall |
| `apps/counter` twice in one boot | consecutive values on the shared heap; with `fork=1` the same value from both; the next boot one ahead of cell 0 |
| `apps/uncommitted` on two boots | committed 1 then 2; the increment made after the commit is gone on the next boot |
| `apps/space`'s first boot | a record across three heap blocks: one transaction of 3 blocks, then one of 2 for the slot-mapped space; 50 exits, 80 ms wall |
| `apps/space`'s later boots | the three blocks mapped at init with the record intact; 46 exits, 49 to 60 ms wall |
| `apps/ping` with `apps/pong` | 117,650 ns per round trip (126 in step 4) |
| `apps/memory`, `apps/channel` with `apps/wait`, `apps/readonly`, `apps/fault`, `apps/idregs` | unchanged |

The images grew by the three constant high-half tables, 12 KiB, and
the runtime's two new files; `sv` is unchanged, 41,024 bytes. Nothing on
the ring path changed; the TCR and TTBR1 writes are in the MMU enable
sequence, before the first doorbell.
