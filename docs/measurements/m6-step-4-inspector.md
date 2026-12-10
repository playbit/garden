# 2026-11-08, M6 step 4, the inspector

`INSTANCE_INSPECT` over sv's tables, the compositor's tree object written after
every composite, the gateway's `CELLS`, `CAPS`, `SPACES` and `TREE`, and
`garden cells`, `caps`, `spaces`, `tree` (docs/m6.md 6 and 9).
[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), headless.
`garden boot` started the guest. Cells were loaded over the port. The tree's
round trip is from `garden`'s send to its DONE, the
records' parsing and printing after it; the compositor's write time is
the header's own, the records and the trailer.

| Measure | Result |
|---|---|
| `garden tree` with `apps/clicker` loaded: 14 nodes | 2.2 ms round trip the first time, the records' 416 bytes each; after a click at 420,220 the tree shows node 16's color changed and the pointer and focus over `cell/2/node/16`: the check acceptance 5 asked for |
| `apps/list`, 102 nodes, 30 of them visible through the group's clip | 0.7 to 1.5 ms round trip; after a wheel step the group's scroll reads 0,-120 and line 1 sits at y -58, not visible, line 31 at 542, visible; the compositor's write 656 µs for the first frame (the object's pages touched for the first time) and 22 µs after |
| `apps/inputbench`'s 1,001 nodes | 5.4 to 8.7 ms round trip; written in 260 µs, 102 pages of the object touched; with `apps/list` beside, 1,103 nodes in 10 ms, written in 93 µs on warm pages |
| the tree before the compositor's first frame | an empty header, frame 0, in 0.9 ms |
| `garden cells`, `caps 2`, `spaces` | the three cells with their states and holdings; the clicker's heap, its Channel to the compositor and its 1 MiB ring; the gateway's heap, two Channels, the Instance, the Input with WRITE and the 4 MiB tree object; 62 spaces, the gateway's heap open by cell 1 |
| the gateway's records one message each, before | 102 nodes in 14 ms: a header and a payload message per record, 70 µs each through sv's write; staged into messages of SYS_MSG_MAX they take 0.7 ms |
| headless runs | `apps/hello` 30,445 ns per sync round trip, 33 ns per batched op; `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/typer`'s 32 keys and "Hello Garden"; `apps/list`'s 25 scrolled messages ending at -520; `apps/rects` `a595d1d4f6dd2afa`; `apps/slide` `73e2fa96e5793556`; `apps/board` up 180 frames; without a gateway the compositor has no tree object and writes nothing |
