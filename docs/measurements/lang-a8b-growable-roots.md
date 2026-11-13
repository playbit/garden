# 2026-11-13, lang A8b, persistent roots that are objects of their own

A persistent root whose type is not fixed-size is a space of its own,
mapped at a run of the space slots in the high half, whose blocks the
cell's fault handler maps at their first touch and grows the space for
when the touch is past its end (docs/lang.md 3, "Persistent roots";
docs/lang_plan.md A8b; `cell/vectors.S`, `cell/mmu_space.c`). The usual
machine (README.md): the Garden image under Virtualization.framework
with nested virtualization, our kernel with 4 KiB pages and
`thp_anon=2M:always` from `run.sh`; `CNTFRQ_EL0` is 24 MHz, so one tick
is 41.7 ns.

## A megabyte of push

`tests.rootgrow` is `tests.grow`'s fill, the same function taking the
`vec byte` by reference, on a persistent `vec byte`: the root emptied
and filled, untimed, to the end of its block 0, then 1,048,576 pushes
of a byte timed into the blocks after it. First where the space has no
block yet, so that the first touch of block 1 is a fault, a
`SPACE_GROW`, a `SPACE_MAP` and `sv`'s first load of a zero block into a
unit of its pool; then a `commit` with `SYNC`, block 0 in it; then the
root emptied and filled again over the same blocks, mapped, loaded and
clean since the commit; then once more, its pages written since the
commit; then a `commit` again. `tests.grow` on the same boots for the
volatile `vec`, the two images turn and turn about, each alone in its
boot, `incognito=1` so that every run's blocks are new. One sitting,
three boots each.

| Measurement | `tests.rootgrow`, three boots | `tests.grow`, the boots between |
|---|---|---|
| 1,048,576 pushes into a block the space did not have / on RAM the cell had never touched | 3,369, 3,382 and 3,337 µs: 3.21, 3.22 and 3.18 ns a push | 1,398, 1,418 and 1,405 µs: 1.33, 1.35 and 1.34 ns |
| the same over blocks mapped and clean since a commit / after `trim`, the page-ins alone | 1,595, 1,582 and 1,608 µs: 1.52, 1.50 and 1.53 ns | 1,163, 1,161 and 1,165 µs: 1.10, 1.10 and 1.11 ns |
| the same over blocks written since the commit / with the pages mapped | 1,142, 1,148 and 1,216 µs: 1.08, 1.09 and 1.15 ns | 1,139, 1,142 and 1,139 µs: 1.08 ns each |
| `commit` of the first fill with `SYNC`: 3 blocks, 770 pages, `sv`'s write 2.3 to 2.4 ms of it | 18.1, 16.1 and 15.8 ms | |
| `commit` of the last with `SYNC`: 3 blocks, 2 pages changed, `sv`'s write 0.35 to 0.40 ms of it | 14.7, 15.0 and 13.5 ms | |

What to take from it:

- **Over pages already written, a persistent root's push is a volatile
  one's,** 1.08 to 1.15 ns against 1.08: the same loop over a 2 MiB
  block entry where the stack has 4 KiB pages.
- **After a commit, the first write to each 4 KiB page is the host's,**
  0.45 ms a megabyte, about 1.7 µs for each of 256 pages: `sv` keeps
  block revisions by the page (docs/revisions.md), so a clean block's
  pages are tracked for their first write again. A volatile `vec`'s
  page-ins after a `trim` cost 0.02 ms a megabyte more than its mapped
  pages; this costs twenty times that, once per page per commit.
- **A block the space did not have costs about 2.2 ms beyond the pushes
  over it,** once per 2 MiB: the fault and the hcalls of the cell's
  own handler, a map `sv` refuses for a block past the space's end, a
  grow and the map, `sv`'s first access, 756 to 768 µs on average
  under its lock over the boot's four by its pool line, and the first
  write to each page as above. A volatile `vec`'s fresh RAM costs 0.3
  ms a megabyte over its mapped pages. Not measured apart: the handler
  and its hcalls alone. The table's numbers are of the handler before
  its map came first; with the refused map added, three more boots of
  the first row, `tests.grow`'s between them at 1.40 to 1.43 ms: 3,583,
  3,373 and 3,433 µs, 3.21 to 3.41 ns a push, within what earlier
  sittings spread over, 3.3 to 3.7 ms.
- **A commit with `SYNC` is mostly the wait for the drive,** 13.5 to 18
  ms of which `sv`'s write is 0.35 to 2.4 ms, as `COMMIT` of 1 block
  with `SYNC` is 9.3 to 10.6 ms (flush-off-lock.md). The second commit
  wrote 2 pages of 3 blocks: the fill wrote the same bytes, which the
  page revisions find unchanged.

## A start

A program of one root, `persist v vec int;` and `fn main = print
"rootstart: " v.len "\n";`, beside one with none, `fn main = print
"nostart: 0\n";`, each booted four times turn and turn about on the
worktree's store: the first boot of the first makes the object, the
later ones open it. Neither program is in the tree: they were built for
this and removed. `sv`'s `wall` of the cell, its start to its exit.

| Start | `wall`, four boots | |
|---|---|---|
| the root's first, which makes its object, its entry and one `COMMIT` without `SYNC` | 3 ms, `sv`'s commit 244 µs | 14 exits |
| the root's later ones, which open the object and load its block 0 at the header's read | 10, 10 and 8 ms; 5, 5, 5 and 8 in a second sitting, turn and turn about with `tests.counter` | 10 exits; three first accesses of about 1.2 ms each, the store's two blocks and the object's |
| no root | 3, 3, 2 and 2 ms | 5 exits |

`tests.rootlimit`'s first start makes 32 objects and commits them with
their entries in one `COMMIT` of 33 blocks: `sv`'s commit took 964 µs.
The start that makes an object waits for no drive, since its commit is
without `SYNC`; a later start's cost is the first loads of the store's
blocks and the object's block 0, which A8a's starts pay for the store
too.

## `tests/hello`

`cell/vectors.S` gained one instruction on the data stacks' page-in, a
bit test that sends a high-half address to the second classification,
and nothing on the doorbell path. `tests/hello` on main's image and on
this one, turn and turn about, `incognito=1`:

| Image | sync round trip | batched |
|---|---|---|
| main's, first | 30,151 ns | 32 ns |
| this change's, first | 28,935 ns | 31 ns |
| main's, second | 29,485 ns | 31 ns |
| this change's, second | 29,538 ns | 32 ns |

The same, within the spread of one image's boots.

## `memset` and `memcpy`, stored upward

`cell/mem.c` stored a call's last 16 bytes before its body, so a copy
into a root longer than its run would have touched past its guard
first. Its last pair now goes after the body, which is the same stores
in another order. `tests/membench` on main's image and on this one,
turn and turn about, three boots each: its check, every length 0 to 300
at every alignment 0 to 15 with guard bytes either side, passed on
every boot; the best of five passes, the range over the three boots:

| Call | main's | this change's |
|---|---|---|
| `memset` 64 B at +0 | 1.6 to 1.8 ns | 1.1 to 1.3 ns |
| `memcpy` 64 B to +0 from +0 | 1.5 to 2.0 ns | 1.5 to 2.0 ns |
| `memset` 4 KiB at +0 | 31.3 to 31.7 ns | 30.8 to 31.7 ns |
| `memcpy` 4 KiB to +1 from +3 | 43.2 to 44.9 ns | 43.4 to 43.8 ns |
| `memset` 1 MiB at +0 | 12.84 to 12.94 µs | 12.80 to 13.00 µs |
| `memcpy` 1 MiB to +0 from +0 | 12.62 to 16.36 µs | 16.37 to 16.48 µs |
| `memset` 4.6 MiB at +0 | 60.3 to 60.6 µs | 60.0 to 60.7 µs |
| `memcpy` 4.6 MiB to +0 from +0 | 77.3 to 77.5 µs | 76.1 to 77.3 µs |

The same within the spread, which for a 1 MiB `memcpy` is 12 to 17 µs
on one image too (memset-memcpy.md). The small `memset` that came out
faster is one comparison fewer before the stores, not a claim worth a
row.
