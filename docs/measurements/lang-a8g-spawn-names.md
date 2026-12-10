# 2026-11-15, A8g's first change, a spawned cell's name and table: what a named spawn costs

A spawn whose function reaches a persistent root now names its cell and
gives it a table of its own: `CELL_FORK` carries a word, and `sv` derives
the table's id from the spawner's and the word, compares it with every
live named cell's and gives the cell that table, which its start reads
before its initializers (docs/lang.md 4,
"Actors"; docs/lang_plan.md A8g). A spawn that names no cell is
`CELL_FORK` with `f = 0`, as before, and its start reads no table. What a
named spawn takes against an unnamed one, and whether the unnamed path,
the ring and a start moved.

[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), one sitting,
load average 5–6 from other sessions. Two kits booted turn and turn about, one
test a
boot, each on a clone of the store image: main at 65994f3 (`sv`, its
initramfs and its binaries) and this change, under one `vzrun` and one
kernel. Five boots of each but `tests/cells` on main, four (the first
boot's lines were lost to the capture).

## A spawn, named and unnamed

`tests.spawnbench`, this change only, since main has no named spawn:
twenty spawns of a function that reaches no root, then twenty under the
name `fred` of a function that reads the program's root from its own
table, the first of them making the table and committing an entry, each
timed by `ticks` from before the spawn to after it, which is the cell's
start done, and each cell waited for to its end, the close of its
channel, so that every spawn after the first is into the slot the one
before left.

| | five boots |
|---|---|
| unnamed: the first spawn, into a slot never used, us | 3,480 / 3,281 / 3,488 / 3,554 / 3,393 |
| unnamed: the second, the first into a slot a cell left, us | 18,837 / 19,623 / 27,294 / 17,844 / 16,977 |
| unnamed: the next 18 on average, us | 1,433 / 1,242 / 1,245 / 1,196 / 1,204 |
| unnamed: the longest of the 18, us | 2,297 / 2,357 / 2,435 / 2,291 / 1,934 |
| named: the first, its table made, us | 1,359 / 1,322 / 1,350 / 1,269 / 1,399 |
| named: the next 19 on average, the table read, us | 1,502 / 1,398 / 1,313 / 1,369 / 1,362 |
| named: the longest of the 19, us | 1,945 / 1,853 / 1,841 / 2,421 / 1,914 |

A named spawn whose table holds an entry is 1.31 to 1.50 ms, an unnamed
one 1.20 to 1.43: about 0.1 ms more, the start's attach of the store and
its read of the entry, and `sv`'s walk of the slots for the name and the
derivation of the store's id, beside a start of a millisecond and more.
The first named spawn, which makes the store's space and commits an
entry, is no slower than a later one, since the commit's wait for the
drive comes after the start.

The second unnamed spawn, the first into a slot a cell left, is 17 to
27 ms in every boot, and no later spawn into that slot is: whatever a
slot's first reuse does, it does once. It is not this change's: a probe
on the same build, with its unnamed spawns first and its named ones
after, had the 18 ms at its second unnamed spawn and none among its
named ones, and docs/measurements/lang-spawn-start.md has the same 20 ms
as the longest of its spawns in both of its builds, unexplained there.
Not explained here either.

## The unnamed path against main

| | main | this change |
|---|---|---|
| `tests/hello`, a synchronous round trip, ns | 31,849 / 32,041 / 31,195 / 30,913 / 31,033 | 31,065 / 31,336 / 31,595 / 31,213 / 31,701 |
| `tests/hello`, batched, ns an op | 36 / 34 / 33 / 33 / 33 | 34 / 33 / 33 / 34 / 33 |
| `tests/spawn`, entry 1 ran after its `CELL_FORK`, the first and the second, us | 4,156, 2,709 / 3,911, 2,317 / 3,774, 2,354 / 4,291, 2,498 / 3,933, 2,316 | 4,155, 2,447 / 3,627, 2,300 / 3,816, 2,424 / 3,830, 2,315 / 3,797, 2,465 |
| `tests/spawn`, its exits | 89 / 90 / 90 / 90 / 89 | 90 / 90 / 90 / 89 / 88 |
| `tests.actors`, main's exits | 36 in each | 36 in each |
| `tests/cells`, a leaf's spawn at the tree's 10th cell, 100th and last, us | 1,686, 1,667, 1,712 / 1,921, 1,728, 1,859 / 1,631, 1,712, 1,803 / 1,735, 1,840, 1,805 | 1,762, 1,957, 2,061 / 1,652, 1,721, 1,738 / 1,551, 1,688, 1,761 / 1,638, 1,734, 1,994 / 1,675, 1,833, 1,741 |
| `tests/cells`, the tree's 122 ends, ms | 54 / 51 / 50 / 55 | 56 / 54 / 51 / 51 / 51 |
| `sv`'s "cells" line at startup: cells the memory holds | about 1,765 in each | about 1,765 in each |

Nothing moved past what the Mac's load moves it by. The ring's path is
not touched: `CELL_FORK`'s handler reads one more argument, and the three
flags `struct cell` gained sit in the padding after `started`; a table
is made only for a named cell, so a tree of cells that keep no roots
costs what it did.

## After the review: the table's id chained

The tables above are of the change's first form, where a named
cell's table was derived from its name's string and its Space object
charged to no share (now the spawner's, as a `SPACE_CREATE`'s is, which
costs nothing a spawn measures). Its review found that a
started cell's name, which may hold a `.`, could equal that string, so
the table's id is now chained from the spawner's key and the word
(sv/space.c, `space_table_id`): one SHA-256 more at a named spawn of a
started cell's child, and `struct cell` 16 bytes larger, 0x8a70 to
0x8a80 a slot, for the table's id a named cell keeps. Measured again on
the final head, three boots of `tests.spawnbench`, the same sitting's
machine:

| | three boots |
|---|---|
| unnamed: the next 18 on average, us | 1,338 / 1,247 / 1,209 |
| named: the first, its table made, us | 1,378 / 1,326 / 1,296 |
| named: the next 19 on average, us | 1,267 / 1,285 / 1,369 |
| `sv`'s "cells" line at startup | about 1,765 / 1,764 / 1,764 |

The same as before the change of the id, within the boots' spread; the
"cells" line counts what the machine's memory holds at startup, which
moves by one between boots of either build.

## Not measured

A named spawn under many live cells, where the walk of the slots for the
name grows with them, as `free_slot`'s walk at every start does (about
15 ns a slot, docs/measurements/cells-table.md); a named cell's start
with many roots or with an object, which is A8a's and A8b's read; the
Pi.
