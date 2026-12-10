# 2026-12-09, one op makes a cell, what a root's and a child's spawn take

[EL0 on the M5 Max](README.md#november-2026-mac-setups), macOS 27.2, 16 KiB
Mac pages, Garden Linux 7.3.3 with 4 KiB pages, four vCPUs, no nesting.
The Mac was shared: its one-, five- and fifteen-minute load averages were
27, 40 and 55 at the end of the runs, so the spread is the Mac's and the
medians are what to read.

Two frozen kits, each its own `sv`, initramfs and test binaries: the
branch before the change (`848c8bbc`, where `CELL_SPAWN` took a catalog
key in its ring words and init's op was another, with an admission path
of its own in `sv`), and the change (`7bb8acd3`, one `CELL_SPAWN` with a
`struct sys_cell_spawn` of 448 bytes and one admission path). The kits
ran turn and turn about, each boot on a clone of the store that it threw
away. The first three rounds ran the before kit first; rounds four to
nine alternated which went first.

- **A root.** A probe in init read the cell counter around its production
  `cell_start`, both `SPACE_OPEN`s included, as
  [the start grants entry](sv-b1-start-grants.md) did. Init started the C
  counter twice under one label in consecutive unused slots, so the second
  start found both records born. One boot a round, nine rounds.
- **A child.** A C program enrolled in the catalog (`prog0=`) spawned
  itself by key 41 times a boot, each with a fresh Channel as the boot
  endpoint, and waited for the child's `ENDED` before the next. The first
  spawn of a boot is reported apart. The op is the time across the
  `CELL_SPAWN` alone, which includes the line `sv` prints for the cell;
  the life is from the op to the `ENDED` of a child that returns from its
  first instruction. Nine boots a kit.
- `tests/hello` in the first three rounds and `tests/cellbench` with
  `mem=10240` in two, which time neither a start nor a spawn and are here
  as the unchanged paths.

| Quantity, median of nine boots (least to most) | Before | After |
|---|---|---|
| Init's start of the C counter, first use, ms | 0.518 (0.435–0.710) | 0.560 (0.421–2.608) |
| Init's start, warm, ms | 0.462 (0.370–1.251) | 0.473 (0.308–1.095) |
| A child's `CELL_SPAWN`, the first of a boot, ms | 0.521 (0.277–2.723) | 0.524 (0.272–2.194) |
| A child's `CELL_SPAWN`, the boot's median of 40, ms | 0.465 (0.363–2.062) | 0.429 (0.369–0.669) |
| A child's `CELL_SPAWN`, the boot's least of 40, ms | 0.318 (0.198–0.788) | 0.258 (0.202–0.420) |
| A child, from the op to its `ENDED`, the boot's mean of 40, ms | 1.111 (0.985–3.316) | 1.063 (0.885–1.783) |

| Quantity, each boot | Before | After |
|---|---|---|
| Hello synchronous, ns/round trip | 1,364, 1,367, 1,454 | 1,312, 1,440, 1,479 |
| Hello batched, ns/op | 7, 7, 7 | 7, 8, 7 |
| `cellbench` reply, ns | 3,168, 3,849 | 3,026, 3,012 |
| `cellbench` first write after commit, ns/block | 88,680, 71,466 | 74,433, 93,091 |
| `cellbench` drop of 128 MiB / 1,024 MiB, ms | 0.803 / 6.208, 0.831 / 6.469 | 0.767 / 6.303, 0.789 / 6.168 |

Neither kind of spawn moved by more than the boots differ among
themselves. A root's spawn copies 448 bytes where it copied 328 and makes
one object more, its Cell object, and init makes one op more for a root
over its life, the drop of that handle after `EXITED`. A child's spawn
copies the struct where it read four ring words and a key. Both are small
beside the slot, the thread and the image, which are the same code for
both kinds now.

The Cell object is one of the root's own 128 (`SYS_OBJECTS_SHARE`): under
init, `tests/cells` grows its tree to 121 cells beside the root where it
grew 122, and to 122 as before when it is booted bare, with no holder of
its Cell handle.

No run was incomplete.
