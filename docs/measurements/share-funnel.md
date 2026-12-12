# 2026-12-09, a share's counts through one set of functions: tests/hello and a table's growth

Every change to a `struct share`'s counts now goes through `share_add`,
`share_sub` and `share_move` in `sv/cap.c`. Each was an inline `+=` or `-=`
before, and is now a call across files and a `switch`, on the paths
that charge a share: a first touch of RAM, a stack alias, an object made
or freed. This entry asks whether that shows.
[bedrock/cap.h, struct share](../../bedrock/cap.h) · [tests/captable](../../tests/captable.c)

The [usual machine](README.md#the-usual-machine): M5 Max host, Garden VM
with EL0 cells, four vCPUs, 2,048 MiB, 16 KiB host pages, no nesting,
`incognito=1`. Other sessions shared the Mac, its load average over one
minute about 3.5.

## The builds and the boots

- **Before**: `cbe0ee5d`, step 2 of the nested limits (PR 158).
- **After**: this change on that commit.

One kernel. Each build's initramfs was kept and booted from a copy, the
two turn and turn about, the order swapped halfway, each test's line of
binaries as `run.sh` gives it (`cellshare=2`). Every boot was complete.

## tests/hello

| Build | Synchronous NOP | Batched NOP |
|---|---|---|
| Before | 1,133 / 1,135 / 1,125 ns | 5 / 5 / 5 ns |
| After | 1,148 / 1,147 / 1,131 ns | 5 / 5 / 5 ns |

Boots in the order before, after, after, before, before, after. The NOP
path reaches no share; the medians, 1,133 and 1,147 ns, are 1.2 % apart,
within the spread of one build in [a share of a half](share-a-half.md#testshello).

## tests/captable

The fill of the table with 65,530 clones grows it from 128 slots to
65,536 a step at a time, each step one `share_add` of its bytes, 511 in
all. The
second fill reuses the free slots and charges nothing.

| Build | Clones as the table grew | Again from its free slots |
|---|---|---|
| Before | 2,499 / 2,563 / 2,513 µs | 1,204 / 1,180 / 1,195 µs |
| After | 2,504 / 2,562 / 2,576 µs | 1,219 / 1,213 / 1,184 µs |

Boots in the order after, before, before, after, after, before. The
medians of the growing fill are 2,513 and 2,562 µs, the spreads
overlapping; 511 calls of a few nanoseconds each are some 2 µs of it.
The 87 spawned cells of every boot filled their tables and the next was
refused at the same clone, 17,275, in both builds.

The timed clone and drop are of a Memory capability, which no share pays
for (only a Space capability's is, `sv/cell.c`, `cell_cap_clone`), so
they reach no share function; best of three, 32 to 35 ns, they moved in
both directions between boots of one build. A message to itself carries
no capability, but its send pays its cost through `share_pay` all the
same (`sv/mailbox.c`, `offer_paid`), one `share_add` of 0 a message, a
call where the base had an inline `+=`. Means of its passes, with a few
handles held / with every slot held:

| Build | A message to itself and its event |
|---|---|
| Before | 1,276 / 1,232, 1,257 / 1,255, 1,225 / 1,247 ns |
| After | 1,232 / 1,252, 1,229 / 1,188, 1,262 / 1,274 ns |

The medians are 1,257 and 1,232 ns with a few handles held, 1,247 and
1,252 with every slot held.

## What it says

On the two paths timed here that call the functions, a message's
`share_pay` once per message and a table's growth once per step,
neither test shows a cost beyond its spread. `tests/hello`'s NOP path
calls none, and its numbers say only that the build moved nothing
else. Step 3b walks a share's parents in these same functions, and its
entry measures a charge at depth one and at the bound.
