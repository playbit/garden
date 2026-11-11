# 2026-11-11, sv's delivery queue and state counts, in place of a mask and a walk by cell

Two things on the cell-to-`sv` path no longer depend on how many cells
there are (sv/cell.c, `deliver`; sv/main.c, `sv_cell_stopped`). The cells
a delivery is asked for while one runs wait in a queue through `struct
cell`, where they were a bit each in a `uint64_t` that a loop over every
slot read; and whether a cell can run, which every `WAIT` that parks
asks, is two counts that `sv_cell_state_set` keeps, where it was a walk
of the table. `SYS_CELLS_MAX` is 8 before and after, so what this
measures is that the path costs what it did; the walk it removes is
eight slots long here. No change in `cell/sys.h` or the cell runtime.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2, 26B123); the Garden
image, Linux 7.3.3, 4 KiB host pages, 4 CPUs and 2,048 MiB, nested under
Virtualization.framework; every boot with `incognito=1`. Before: `main`
at c5cfd43 with the two steps before this one, `sv_cell` and the named
constants, which change no behaviour. After: this change on them. One
checkout and one set of app images, booted turn
and turn about on the initramfs of either `sv`, three boots a side, a
boot each of `apps/hello`, `apps/ping` with `apps/pong`, and
`apps/handoff`, whose three passes of 1,000 are the three numbers of a
boot. The load average was 2.7 to 3.1, and a person was at the Mac for
five of the six rounds.

| Measure | Before | After |
|---|---|---|
| `apps/hello`, sync, ns per round trip | 29,662 / 29,172 / 29,241 | 29,212 / 29,321 / 29,331 |
| `apps/hello`, batched, ns per op | 32 / 31 / 32 | 31 / 31 / 32 |
| `apps/hello`, exits | 1,001,035 | 1,001,035 |
| `apps/ping` with `apps/pong`, standing, ns per round trip | 103,588 / 106,474 / 108,544 | 105,665 / 104,911 / 109,306 |
| the same, batched: the send and the `WAIT` in one doorbell, handed off | 58,391 / 58,464 / 59,116 | 58,427 / 58,525 / 60,618 |
| the same, counted | 103,448 / 106,715 / 110,016 | 106,735 / 109,453 / 109,413 |
| ping and pong, exits | 5,038 and 5,010 to 5,011 | 5,037 to 5,038 and 5,010 to 5,011 |
| ping and pong, `sv`'s line | 1002 taken, on the three | 1002 taken, on the three |
| `apps/handoff`, an exit (a NOP), ns, nine passes | 28,885 to 29,707 | 28,938 to 29,956 |
| `apps/handoff`, a round trip in two doorbells a side, ns | 103,107 to 110,610 | 103,951 to 110,250 |
| `apps/handoff`, a round trip in one doorbell a side, ns | 57,859 to 58,425 | 57,961 to 59,489 |
| `apps/handoff`, `sv`'s line | 3007 taken, 2 recalled for an event, 1 ended by the lender's stop, 2 by the borrowed cell's | the same |

What to take from it. Nothing moved: every row's two columns overlap,
and the rows that swing, the round trips in two doorbells a side, swing
by the boot and not by the build (the second and third rounds were slow
for both). The counts are the same to the exit and to the hand-off.
`apps/hello` never delivers to a second cell and parks no `WAIT`, so it
shows only that a doorbell's own delivery costs what it did; ping and
pong and `apps/handoff` park a `WAIT` in every round trip and take the
count's path each time.

Not measured: more than three cells, and so the cost the walk had with
a table of thousands of slots, which is what the change is for; that
belongs to the change that raises `SYS_CELLS_MAX`.
