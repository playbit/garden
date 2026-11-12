# 2026-11-11, a share of the pool per slot and objects freed by count: what the ops cost

docs/m6.md decision 5: `sv` frees an object when its last capability is
destroyed, and charges what a cell's ops make to the cell's slot, up to a
share (`SYS_MEMORY_SHARE`, `SYS_OBJECTS_SHARE` in `cell/sys.h`). The ring,
the doorbell and the exit path are as they were; `MEM_CREATE` now looks
for a run of free units in a map of the pool where it bumped a pointer,
`CAP_DROP` of an object's last capability zeroes and gives back its
units, and every capability made or destroyed moves a count. The usual
machine (docs/measurements/README.md): Mac17,7, Apple M5 Max, macOS 27.2;
the Garden image, Linux 7.3.3, 4 KiB host pages, 4 CPUs and 2,048 MiB,
nested under Virtualization.framework; every boot with `incognito=1`.
Before: `main` at f3915bf, built in a checkout of its own. After: this
change on it. The two booted turn and turn about, three boots a side, so
a row's two columns differ by `sv`, and for the first three rows by
nothing else. The load average was 3 to 4.

| Measure | Before | After |
|---|---|---|
| `apps/hello`, sync, ns per round trip | 29,806 / 29,804 / 28,594 | 31,823 / 28,644 / 28,475 |
| `apps/hello`, batched, ns per op | 33 / 31 / 31 | 33 / 31 / 31 |
| `apps/ping` with `apps/pong`, standing, ns per round trip | 101,840 / 112,805 / 101,699 | 103,141 / 103,720 / 102,099 |
| the same, batched | 57,295 / 57,199 / 57,515 | 57,168 / 56,963 / 57,407 |
| the same, counted | 102,114 / 102,223 / 101,288 | 102,219 / 104,017 / 102,238 |
| a Memory object of 1 MiB made and dropped, `MEM_CREATE` and `CAP_DROP`, two doorbells, ns | 61,502 / 61,067 / 59,958, over 400 | 65,023 / 65,476 / 65,216, over 2,000 |
| a Channel made and both ends dropped, three doorbells, ns | refused at round 54 on all three boots | 87,124 / 87,709 / 87,449, over 2,000 |

The first five rows are within what a boot moves them by: nothing on the
path of a doorbell or of a message changed. The capability that crosses
in ping's greeting is counted in both.

Making and dropping an object costs about 4.5 µs more, on two exits of
about 30 µs each: the walk of the pool's map of 8,192 units, first fit,
and the zeroing of 1 MiB at the drop, which the next object's maker used
to get for nothing since a unit was never used twice. The before column
is `apps/churn`'s loop cut to 400 rounds, since `main` has 512 MiB to
bump through; the after column is the loop as committed, 2,000 rounds,
2 GiB through a share of 64 MiB.

The Channel row has no before: after the 400 objects of the row above,
`main`'s table of 512 was full at the 54th Channel, which is the limit
this change removes. After, 2,000 Channels are 4,000 entries through a
share of 128, about 87 µs for the three doorbells and the two discards.

What to take from it: the share and the freeing are paid where objects
are made and dropped, a few microseconds beside the exits, and nowhere
else. Not measured: an object of a block or more, whose blocks go back
to the host by `madvise` at the drop and fault in again at the next
object's first touch (`apps/churn` makes 16 of 4 MiB and checks that
they are zero, untimed); a pool fragmented by long-lived objects, where
the first fit walks further; a Raspberry Pi 5.
