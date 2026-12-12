# 2026-12-09, shares nest: a charge at depth 1, 2 and 8, and four tests under init

A share may hang from another (`sv/cap.h`, `struct share`, `parent`).
`share_add` and `share_sub` carry each count's bytes up the chain, and
the fit check asks every share on it (`sv/cap.c`, `share_chain_fits`).
A root's share is a top: no cell's share hangs from another yet. This
entry measures what the walk costs, alone on the host and in the tests
the plan names, and why roots don't hang from init's share.
[bedrock/cap.h, struct share](../../bedrock/cap.h) · [The step before it](share-funnel.md)

## The walk alone, on the host

The functions compiled from `sv/cap.c` with `xcrun clang -O2` and
captest's host stubs (a scratch program, in no commit), on the M5 Max,
20 million of each, the first pass of three runs. A charge of a block of RAM and its
return at the foot of a chain, and `share_chain_fits` of 4 KiB from the
foot:

| Build | Depth | A charge and its return | The chain's check |
|---|---|---|---|
| Before (step 3a) | 1 | 1.44–1.82 ns | |
| After | 1 | 4.77–4.97 ns | 2.13–2.24 ns |
| After | 2 | 6.39–6.62 ns | 3.36–3.42 ns |
| After | 8, `SYS_SHARE_DEPTH_MAX` | 11.78–12.39 ns | 10.11–10.48 ns |

At depth 1 the pair costs 3 ns more than before, which this entry does
not attribute: guarding the return's `share_held` (whether the share
still holds anything) with the parent saved a review's run 0.4 ns of
it. Each share up the chain adds about 1 ns to the pair and 1.3 ns to
the check.

## In the guest

The [usual machine](README.md#the-usual-machine): M5 Max host, Garden VM
with EL0 cells, four vCPUs, 2,048 MiB, 16 KiB host pages, no nesting,
`incognito=1`. Other sessions shared the Mac, its load average over one
minute 3 to 5.5.

- **Before**: step 3a at `e53e278e` (PR 159).
- **After**: this change on it at `d807e34f`, roots' shares as tops.
  The commit after it drops a term of the start's chain check that was
  0 on every path measured here.

One kernel and one `init.bin`, which this change doesn't touch. Each
build's initramfs was kept and booted from a copy. Four rounds, before
then after, then the order swapped, and four more rounds of
`tests/cells`. `tests/hello` ran on a line of its own (`cellshare=2`);
the others under init with `first=1`. Every cell's share is a top, so
every charge here walks a chain of one. Every boot was complete.

| Test | Before | After |
|---|---|---|
| `tests/hello`, synchronous NOP (batched 5 ns in all) | 1,140 / 1,099 / 1,107 / 1,127 ns | 1,133 / 1,101 / 1,120 / 1,103 ns |
| `tests/cells`, a leaf's spawn at the tree's 10th / 100th / last cell, medians of eight boots | 274 / 300.5 / 363 µs | 274 / 298.5 / 322 µs |
| `tests/captable`, the clones as the table grew (511 charges) | 2,591 / 2,461 / 2,654 / 2,532 µs | 2,722 / 2,471 / 2,453 / 2,571 µs |
| `tests/captable`, a clone and its drop, best of three | 32.58 / 31.82 / 33.09 / 32.76 ns | 33.01 / 32.28 / 33.53 / 32.37 ns |
| `tests/captable`, a message to itself (one `share_pay`) | 1,230 / 1,176 / 1,234 / 1,221 ns | 1,187 / 1,172 / 1,193 / 1,223 ns |
| `tests/objbench`, 16,384 objects created and written, the commits' time taken out | 1,641 / 1,631 / 1,675 / 1,585 ms | 1,631 / 1,627 / 1,593 / 1,594 ms |

A leaf's spawn at the last cell ran 317 to 609 µs before and 302 to
377 after, the 609 one boot's; the other columns' medians are within
2 µs. No line moves beyond its spread: a few nanoseconds a charge is not
to be seen in operations of a microsecond and more.

## Roots under init's share: refused before the room

The plan hung a root's share from its starter's, init's, whose limit is
the machine's room measured at `sv`'s start. Built that way (this PR at
`cbb5098f`, with `root_install` hanging the share), three `tests/swell`
under init (`first=3`) were stopped by init's share, where step 3a's
were stopped by the room:

| Build | Cells at once, at the most | What refused |
|---|---|---|
| Step 3a, two boots | 163, 163 | "no room for a cell's start", 1,790 MiB available, 1,758 of them promised |
| Roots under init's share, two boots | 152, 152 | "RAM refused: 3 starts and 2 units past their slot's share" |
| Roots as tops (this PR), two boots, and 3a beside each | 163, 163 (3a: 167, 163) | "no room for a cell's start" |

When the room refused, the roots had been promised 1,758 MiB, less than
init's limit of 1,770 MiB: init's share refused first because a share
counts more than the room keeps, a RAM unit whole, where the room's
recount gives absent pages back, and a pool Memory object's whole size,
where the room is asked for its fresh pages. And init's own charges, such as a role
restart's Channel pair, would compete with every root's memory. So a
root's share is a top here, and the room bounds what the roots hold
together. Every other share-filling test under init gave the same lines
in both shapes, apart from the room at boot.

## What it says

With every share a top, the walk costs about 3 ns a charge and its
return, and no test here shows it. At the bound a charge, its return
and its check cost about 22 ns together, which a chain of eight shares
would add to every charge of its foot.
