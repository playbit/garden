# 2026-11-09, S1, init holds the roles

docs/source_plan.md S1: `sv`'s role options became an init cell that
holds every root capability and wires the compositor, the gateway, the
replicator and their clients with ordinary ops (docs/source.md 8). The
ring, the doorbell and the exit path are untouched; what changed on the
cell-to-`sv` path is `CELL_START`, which reads a struct, and that a load
through the gateway is now a request to init and its reply. Apple M5
Max, macOS 27.2, the Garden image (Linux 7.3.3) under
Virtualization.framework with nested virtualization, 4 KiB host pages,
the memory display, every boot on a clone of the store (`incognito=1`).
Before: `main` at 5213f67, one boot of each recipe. After: this change,
three boots where three numbers stand. The before and after boots were
not interleaved.

| Measure | Before | After |
|---|---|---|
| `apps/hello` alone (the bare form), sync, ns per round trip | 31,219 | 29,440 / 30,054 / 30,473 |
| the same, batched, ns per op | 35 | 31 / 33 / 33 |
| the same, exits | 1,001,035 | 1,001,035 |
| `apps/hello` started by init (`first=1`, no role), sync | not possible | 28,220 / 28,419 / 30,271 |
| the same, batched | | 30 / 32 / 32 |
| the same, exits: hello's, and init's for the whole run | | 1,001,035, and 13 |
| `garden load` of `apps/clicker` as a client, to its DONE | 3,583 µs | 3,825 and 4,118 µs |
| its first frame after the load | 9,784 µs | 10,840 and 13,184 µs |
| `garden load` of `apps/list` as a client into a slot a cell left, to its DONE and to its first frame | 9,193 and 20,260 µs | 5,265 and 11,802; 9,374 and 14,992 µs |
| an `INPUT` record to its DONE, 14 records | min 451, mean 620, max 741 µs | min 359, mean 421, max 477 µs |
| the 17 `run.sh` recipes with and without a role (rects, two rects, the clickers in C and in the language, typer, list, slide, board, badring, inputbench, scenebench, framebuffer with input, hello, wait, ping and pong, spawn) | | every cell's own lines the same word for word but for times; every frame hash the same (`apps/rects` frames 1 to 3 `a595d1d4f6dd2afa`); every run's exit the same |
| the desktop through `garden`: three loads, a stop, a refused stop of the compositor, the tree, halt | cells 0, 1 and 2 | the same indices: init is cell 7, a load takes slot 2 |
| after the review's fixes (the Display's buffers unmapped when the capability leaves, the incarnation in `EXITED` and out of `CELL_START`, reserved slots): `apps/hello` alone, two boots | | 29,474 and 29,537 sync, 31 and 33 batched, 1,001,035 exits; a load of `apps/clicker` 4,441 µs to its DONE and 9,643 µs to its first frame; the 17 recipes the same lines and hashes again |
| the review's stress of the gateway's requests: about 1,490 starts of a cell that exits at once, one request at a time | 121 of 1,491 starts took a slot whose `EXITED` init had not read, and init then never ended | 0 of 1,484, and init exits; with the compositor 70 `CLIENT` lines against 70 gone, where 5 clients were dropped |

Hello's numbers sit inside the spread of the mailbox entry
(lang-b2-mailbox.md), 28.8 to 31.5 µs a round trip: a cell that is not
init runs the path it ran, and init beside it waits and costs 13 exits
in thirty seconds. A load through init costs one more message each way;
the two boots give 0.2 to 0.5 ms on the 3.6 ms before, which one boot
before does not make a measurement of. Not measured: `display=1` with
the Mac's devices, where the Display's holder changes thread priority as
the capability moves from init to the compositor.
