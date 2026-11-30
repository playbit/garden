# 2026-11-06, M1 step 4, the window region in the stage-1 map

Added a third level-1 entry for the window region and two dispatch ops. One
`apps/hello` run on the [step 3 setup](m1-step-3-hello.md) gave 31,005 ns
synchronous, 33 ns batched, 1,001,033 exits and 31,041 ms wall, within the step
3 spread. Creating, mapping, writing and reading 1 MiB plus refusal checks in
`apps/memory` took 17 vCPU exits and 9 ms wall.
