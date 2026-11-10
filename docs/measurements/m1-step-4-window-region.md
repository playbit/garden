# 2026-11-06, M1 step 4, the window region in the stage-1 map

Step 4 adds a third level-1 entry to the cell's constant tables (the
window region) and two ops to `sv`'s dispatch, nothing on the doorbell
path itself. One `apps/hello` run on the Garden image afterwards, same
machine and image as M1 step 3: 31,005 ns per synchronous round trip, 33
ns batched, 1,001,033 exits, 31,041 ms wall. Inside the step 3 spread;
no change. `apps/memory` (create, map, write and read 1 MiB, the
refusals) takes 17 vCPU exits and 9 ms of wall time.
