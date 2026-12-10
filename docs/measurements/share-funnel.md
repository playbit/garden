# 2026-12-09, a share's counts through one set of functions: tests/hello and tests/captable

Every change to a `struct share`'s counts now goes through `share_add`,
`share_sub` and `share_move` in `sv/cap.c`. Each was an inline `+=` or `-=`
before, and is now a call across files and a `switch`, on the paths
that charge a share: a first touch of RAM, a stack alias, an object made
or freed. This entry asks whether that shows.
[sv/cap.h, struct share](../../sv/cap.h) · [tests/captable](../../tests/captable.c)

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

A clone and its drop charge and repay an object of the cell's share
each; a message to itself charges its capability to the sender while it
travels. Means of the test's own passes, with a few handles held / with
the table full.

| Build | A clone and its drop | A message to itself and its event |
|---|---|---|
| Before | 32.96 / 33.14, 32.51 / 32.66, 32.35 / 32.26 ns | 1,276 / 1,232, 1,257 / 1,255, 1,225 / 1,247 ns |
| After | 32.24 / 32.48, 33.99 / 32.38, 34.91 / 33.58 ns | 1,232 / 1,252, 1,229 / 1,188, 1,262 / 1,274 ns |

Boots in the order after, before, before, after, after, before. The
medians of the clone and its drop with a few handles held are 32.51 ns
before and 33.99 after; with the table full 32.66 and 32.48. A message
to itself, 1,257 and 1,232 ns, and 1,247 and 1,252. No column moves
beyond the spread of the build before it.

## What it says

The call costs no time either test can see. Step 3b walks a share's
parents in these same functions, and its entry measures a charge at
depth one and at the bound.
