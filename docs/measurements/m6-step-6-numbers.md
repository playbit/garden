# 2026-11-08, M6 step 6, the numbers of acceptance 6

What docs/m6.md 8, item 6, asked for and steps 1 to 5 had not measured
(docs/m6.md 9). [Nested KVM on the M5 Max](README.md#november-2026-mac-setups),
headless. `garden boot` started the compositor and gateway. Other cells were
loaded over the port.
The ping's round trip is in m6-step-1-agent-port.md and m6-step-5-mcp.md
(min 64 to 102, mean 74 to 116 µs), the load to its first frame in M6
step 5 (7.7 to 11.5 ms for the clicker's 76 KiB). `INSTANCE_INSPECT`'s time is
the gateway's, around its hcall, printed on its halt line.

| Measure | Result |
|---|---|
| a record from `garden` to the cell's reading of its message: `apps/inputbench` loaded as a client, its script replayed by `garden input -f apps/inputbench.input`, idle | from `sv`'s stamp, the record's arrival at `INPUT_WRITE`: 12 rects min 182, mean 294, max 468 µs over 61; 1,000 rects min 135, mean 420, max 679 over 131. `garden`'s send to its DONE for the same records min 207, mean 425, max 803 µs; the send to the stamp is the port one way, half a ping, about 40 µs of that |
| the same with two `apps/hello` busy beside | 12 rects min 115, mean 151, max 219; 1,000 rects min 126, mean 229, max 319; the send to DONE min 157, mean 212, max 352 µs. Busy is faster, as M5 step 5 found: an idle host wakes a sleeping vCPU slowly |
| a click to the frame that shows it, the same runs | mean 9.6 ms idle, 9.3 busy: the vblank's wait, as the scripted run's (M5 step 5) |
| the tree's write per frame, 13 nodes (`apps/inputbench`'s first phase) | 740 to 875 µs for the compositor's first frame, the object's pages touched; 6 µs on the frames after |
| 1,001 nodes (its second phase, by a click and a key over the port) | 190 µs; `garden tree` 4.9 to 5.1 ms through the port, 416 KiB of records |
| 6,006 nodes: six inputbench clients in their second phase, the most six client slots hold | 1,134 to 1,374 µs the first frame at that size, 610 pages touched; 369 to 375 µs on the frames after; `garden tree` 26 to 46 ms through the port, 2.4 MiB of records. `SCENE_TREE_NODES_MAX` is 8,192, which no app there is reaches |
| `INSTANCE_INSPECT`'s cost as the gateway pays it, 300 calls: 100 each of CELLS over 8 slots, CAPS of the gateway, SPACES of the store | min 33 to 34, mean 38 to 40, max 77 to 97 µs on two boots; the sync exit and its return are 30 µs of it (`apps/hello` above), the records the rest |
| headless runs | `apps/hello` 29,580 ns per sync round trip, 31 ns per batched op; `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/typer`'s 32 keys and "Hello Garden"; `apps/rects` `a595d1d4f6dd2afa`; `apps/fault` its record and the run's end |
