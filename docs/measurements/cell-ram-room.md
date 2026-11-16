# 2026-11-14, a cell's RAM past its first two blocks asked of the machine's room and its slot's share (PR 175, step 2): what is refused, and a block's first store against main

With this change a cell's RAM past its first two blocks is promised to
the machine's room and charged to its slot's share of RAM: its `.bss` at
its start, which `SPAWN` and `CELL_START` refuse with `SYS_E_FULL`, and
each block of its data stacks' pool at its first touch, which is handed
back to the cell as an external abort and ends it. A slot's share is an
eighth of what the machine held at `sv`'s startup. The step before,
docs/measurements/cell-ram-first-touch.md, committed blocks at their
first touch without asking.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework; every boot with `incognito=1`. Main at 46a909a
and this change, each built in a worktree of its own, booted turn and
turn about, main first in the first and third rounds. Two other
sessions' VMs ran on the Mac throughout the timed sitting, and the load
average rose from 6.4 to 11.1: the numbers below are this sitting's, and
the first-touch entry's are the cleaner ones for what the exit costs.

## What is refused

`sv` says at startup: "a slot's share of RAM past its cells' first 4 MiB
222 MiB", of a machine that holds about 1,781 MiB then.

| run | what happened |
|---|---|
| a C cell touching one data stack a page at a time, alone | refused at byte 235,102,208 of its stack, past its share: `sv`'s line, the cell's `cell: stack 0: sv has no RAM for byte 235102208`, its fault record; the run goes on |
| the same, two at once | each refused at the same byte, for its own share; the run goes on |
| `tests/swell`, four trees | 21 leaves a tree, the next `SPAWN` `SYS_E_FULL` for the share; each root's stack refused at byte 4,288,512 for the share; `sv`: 4 starts and 4 blocks past a share, none for the room |
| `tests/swell`, eight trees, 256 MiB of Memory objects between the roots | 16 to 21 leaves a tree; `sv`: 5 starts and 2 blocks refused for the room, 3 starts and 6 blocks past a share; two roots grew all 48 MiB |
| `tests/promise`, three trees | 21 leaves a tree, refused for the share, where step 1, which asked as main does, stopped them at the machine's memory, 244 cells between the three; every page of the roots' 64 MiB written and read back |
| a C cell touching one page in every 2 MiB of 64 stacks, so that a level-3 table is a fresh block's first page | refused inside the page-in, `FAR_EL1` the table page's RAM address: the cell's line named stack 56 and the byte, its fault record followed, and the run went on |

On main the first two end the run in the kernel's out-of-memory panic,
the second at once and the first at its 1 GiB on a machine of 2 GiB;
four trees of the old `tests/swell` did too
(docs/measurements/cell-ram-1g.md).

## A block's first store, and tests/hello

The same test as docs/measurements/cell-ram-first-touch.md: the first
store into each of 64 blocks the cell never touched, timed one by one.
A first touch now asks the share and the room (`room_has`, a read of
`MemAvailable` and three sums) before its memslot.

| | main | this change |
|---|---|---|
| a block's first store, median of 64, by round | 652, 683, 652 µs | 694, 711, 933 µs |
| the same, this change less main | | +41, +29, +281 µs |
| the test's exits | 20 | 84 |
| `tests/hello`, a synchronous round trip, by round | 32.0, 31.3, 32.7 µs | 30.8, 32.7, 38.0 µs |

- Rounds one and two, +41 and +29 µs a block, are within the +45 µs the
  first-touch entry measured for the exit without `room_has`; the third
  ran with the load at 11 and is not taken. No cost of `room_has` on
  that path stands out of the spread here.
- `tests/hello` makes the same exits on both builds, and its doorbell's
  path is unchanged; its third round ran at the same load.
- `tests/cells` died with "Internal Virtualization error" in both builds
  in the first two rounds, the failure two instances making cells at
  once give on this Mac; the spawn is not compared.

## After main at fa0f894, and the recount

Main moved under this change: rsms/garden#183 made `sv`'s static data
17.7 MiB larger, which `sv` counts as promised, so a slot's share, an
eighth of what the machine holds at startup, is 220 MiB. The same
machine, the same day, every boot with `incognito=1`, this change merged
with main at fa0f894:

| run | what happened |
|---|---|
| the runaway of the first table, alone and two at once | each refused at byte 233,009,152 of its stack, past its share of 220 MiB |
| `tests/swell`, four trees | 21 leaves a tree; each root's stack refused at byte 2,195,456, for its share |
| `tests/swell`, eight trees, two runs | 14 to 21 leaves a tree; `sv`: 2 starts and 4 blocks past a share, 6 starts and 1 or 2 blocks for the room; 5 of the 16 roots grew all 48 MiB |
| `tests/promise`, three trees | 21 leaves a tree, refused for the share |

Where the three sums would say no, `sv` counts what is owed again from
`/proc/self/pagemap`, under its lock (sv/room.c, `owed_recount`), as it
does twice at startup. Timed with a counter in `sv` that is not part of
this change:

| run | recounts | the longest | the mean |
|---|---|---|---|
| `tests/swell`, eight trees, two runs | 20 and 15 | 819 and 823 µs | 582 and 566 µs |
| `tests/promise`, three trees, and the runaway, refused for a share | 2, at startup | 77 to 84 µs | |

- A recount reads the pages of a block only while no count has found it
  whole: the blocks of cells' RAM past their first two, each promised
  whole, so at most what the room held at startup, about 890 blocks on
  2,048 MiB, and the Memory pool's blocks that hold an object. At about
  1.2 µs a block (docs/measurements/memory-room.md), the RAM's part is
  about a millisecond at most.
- Main read the Memory pool's blocks at every question, yes or no; this
  change reads them only where the sums say no, which is a refusal or
  close to one.

## Not measured

- `room_has` alone.
- A spawn against main, in a quiet sitting.
- A start into a slot whose last cell committed many blocks: measured
  since, in [cell-ram-first-touch](cell-ram-first-touch.md).
