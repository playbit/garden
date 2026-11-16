# 2026-11-14, a cell's RAM committed a block at its first touch (PR 175, step 1): a block's first store, tests/hello and a spawn against main

A cell's RAM was one memslot of 1 GiB. With this change a start sets two
memslots: the blocks the image's word names (cell/sys.h, `SYS_IMAGE_RAM`)
and the boot state. Every other block gets its memslot at the cell's
first load or store in it: an exit to `sv`, which sets the memslot and
runs the access again (sv/cell.c, `ram_access`). Nothing is refused for
the memory yet. This entry has what that costs a block, and what it
costs the ring and a start, which it should not touch.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework; every boot with `incognito=1`. Main at 46a909a
and this change on it, each built in a worktree of its own and booted
with its own `run.sh`, turn and turn about. Two sittings of three rounds:
main first in each round in the first, this change first in the second.
Other sessions' VMs ran on the Mac throughout: the load average was 3.2
to 6.0, and 13 once in the second sitting's last round. A range is over
boots.

## A block's first store

A test that is not in the tree stored one byte into each of 64 blocks
the cell had never touched, at 400 to 526 MiB into RAM, and timed each
store with `CNTVCT_EL0` (24 MHz). Then it stored into the next page of
each block, which is in a block already committed. On main every block
of RAM has its memslot from the start, so the first store is the host's
stage-2 fault alone, which backs the block with a huge page. With this
change it is that, and the exit before it.

| | main | this change |
|---|---|---|
| a block's first store, median of 64, six boots | 623 to 713 µs | 670 to 710 µs |
| the same, by round, this change less main | | +13, +56, +72, +42, -2, +63 µs |
| the store to the block's next page, median of 64 | 1.2 to 1.5 µs | 1.2 to 1.5 µs |
| the test's exits | 20 | 84 |

- A block's first touch costs about 45 µs more, from the median of the
  six rounds' differences. That is one exit: 64 more for 64 blocks.
- This is against the 620 to 710 µs the host takes to back the block, so
  a stack that grows into fresh RAM grows about a fifteenth slower. A
  block once committed costs nothing more.
- Not measured apart: the memslot set within the exit, which
  docs/measurements/memslot-wait.md puts at 17 µs at the median.

## tests/hello

| | main | this change |
|---|---|---|
| a synchronous round trip, first sitting | 29,994, 30,313, 29,967 ns | 30,004, 31,005, 33,103 ns |
| the same, second sitting | 30,922, 31,849, 31,044 ns | 30,809, 32,349, 39,934 ns |
| a batched op | 32 to 33 ns | 32 to 33 ns |
| the run's exits | 1,001,036 | 1,001,036 |

The doorbell's path is unchanged in code, and both builds make the same
exits. The 39,934 ns ran while the load average went to 13; without it,
this change's five are 30.0 to 33.1 µs and main's six 30.0 to 31.8, in
which round, not build, decides the order. No difference is claimed.

## A spawn

`tests/cells`, one tree, a leaf's spawn to its byte at the tree's 10th
cell, its 100th and its last. A start sets one memslot more, the boot
state's.

| | main | this change |
|---|---|---|
| first sitting | 1.53 to 1.69 ms | 1.56 to 2.03 ms |
| second sitting | 1.70 to 2.32 ms | 1.58 to 1.88 ms |
| every cell of the tree ended, after the root's drop | 48 to 64 ms | 47 to 56 ms |

Each sitting has the other build faster, so the extra memslot, about
17 µs by the entry cited above, is under the spread.

## A start into a slot whose last cell committed 100 blocks

That VM and its memslots are destroyed at the slot's next start
(sv/cell.c, `slot_vm`), under `sv`'s lock; the RAM's pages went where
the cell ended. Measured on 2026-11-15, on the tree d649c62 committed:
c5dd3ec with the fixes of the PR's second review, none of them on this
path, built before they were committed. A cell, not in the
tree, spawns a child that stores into 100 blocks past its start's and
exits, then times the `SPAWN` of a child that does nothing into the
slot it left, then that of another into the slot that one left, each to
the op's return. 12 rounds a boot, three boots, slot 1 every time, on
huge pages; the load average was 4.7 to 5.8. A range is over boots.

| a `SPAWN` into a slot whose last cell held | min | median | max |
|---|---|---|---|
| 102 memslots: 100 blocks, the start's and the boot state's | 271 to 287 µs | 313 to 347 µs | 0.42 to 0.92 ms |
| 2 memslots | 220 to 266 µs | 261 to 284 µs | 287 to 349 µs |

The median of a round's difference is 55 to 61 µs, about 0.6 µs a
memslot: the host's end of a VM's memslots and of their stage-2
entries, under `sv`'s lock. The PR's second review measured 10 to 35 µs
more at the median with a cell of its own, at a load average of 3.4 to
4.5. On 2,048 MiB a slot's cells commit at most 110 blocks at first
touches, its share, so this is about the most a start pays for it there.

## Not measured

- The Raspberry Pi.
