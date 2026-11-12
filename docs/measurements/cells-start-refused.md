# 2026-11-11, a start the host refuses is a result, a spawn and a round trip before and after

The change makes a cell's VM in one function that gives back what it
made when the host refuses a step (sv/vm.h, `vm_make`), makes a slot's
thread before the cell, and opens `/dev/kvm` once for every VM. Nothing
on the ring, the doorbell or the exit path changed; the path a start
takes did. Measured: whether a spawn or a round trip costs another
time than on main.

The usual machine (docs/measurements/README.md), nested, 4 KiB host
pages, nobody at the Mac. `sv` built from main (bf98351) and from the
change, each in an initramfs of its own, booted turn and turn about on
one set of images, each boot `incognito=1`:

- `apps/spawn`, seven boots each: the two times it prints from a SPAWN
  to the spawned cell's first instruction, into slots never used, so 14
  values a build.
- `apps/churn`, seven boots each: the wall time of the cell, which
  spawns and ends 170 cells into slots that were used before, among its
  other work.
- `apps/hello`, three boots each.

| | main | the change |
|---|---|---|
| a SPAWN to the cell's first instruction, us | 3,430 to 5,504, median 3,647 | 3,475 to 5,322, median 3,651 |
| `apps/churn`, wall ms | 2,173 to 2,240, median 2,210 | 2,037 to 2,223, median 2,170 |
| hello, ns a round trip | 29,038 to 29,220 | 29,061 to 29,835 |
| hello batched, ns an op | 31 to 32 | 31 to 33 |

Nothing moved: every range of one build lies within the other's or
overlaps it, and the medians of a spawn are 4 us apart of 3,650. No
row of the current numbers changes.

Not measured: a start that is refused, which no program should make
often; and the descriptor a cell no longer holds, which is a count, two
where there were three.
