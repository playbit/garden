# 2026-11-08, after K1, the default store

[K1 step 4 setup](k1-step-4-numbers.md), fresh store. Each cell had a store
beside its heap. The supervisor derived and created the space at boot, and the
runtime mapped it on the first `cell_store()`.

| Run | Result |
|---|---|
| `apps/hello` | 29,404 ns per sync round trip, 31 ns batched, 1,001,035 exits: unchanged, since a cell that never asks for its store never maps it |
| `apps/notes`, boots 1 and 2 | found 0 then 1 notes, 10 blocks a commit, 60 and 51 ms wall |
| `apps/notes` with `fork=0` | `sv` forks heap and store together; the boot finds 2 notes and posts the third into the forks, 74 ms |
| `apps/notes` after it | finds 2 notes: the fork's commit touched neither original |
| `apps/kv`, `apps/counter` | unchanged |
