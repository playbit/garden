# 2026-12-09, shares nest: a charge at depth 1, 2 and 8, and four tests under init

A root's share now hangs from its spawner's. `share_add` and `share_sub`
carry each count's bytes up the chain, and the fit check asks every
share on it (`sv/cap.c`, `share_chain_fits`). This entry measures what
that walk costs, alone on the host and in the tests the plan names.
[sv/cap.h, struct share](../../sv/cap.h) · [The step before it](share-funnel.md)

## The walk alone, on the host

The functions compiled from `sv/cap.c` with `xcrun clang -O2` and
captest's host stubs (a scratch program, in no commit), on the M5 Max,
20 million of each, five passes. A charge of a block of RAM and its
return at the foot of a chain, and `share_chain_fits` of 4 KiB from the
foot:

| Build | Depth | A charge and its return | The chain's check |
|---|---|---|---|
| Before (step 3a) | 1 | 1.64–1.68 ns | |
| After | 1 | 4.41–5.00 ns | 1.87–2.16 ns |
| After | 2, a root under init | 5.65–5.74 ns | 2.98–3.36 ns |
| After | 8, `SYS_SHARE_DEPTH_MAX` | 6.70–7.14 ns | 10.70–11.01 ns |

At depth 1 the pair costs 3 ns more than before: the weight of the
count and, at each return, `share_held` to see whether the share still
holds anything. Each share up the chain adds about half a nanosecond to
the pair and 1.3 ns to the check.

## In the guest

The [usual machine](README.md#the-usual-machine): M5 Max host, Garden VM
with EL0 cells, four vCPUs, 2,048 MiB, 16 KiB host pages, no nesting,
`incognito=1`. Other sessions shared the Mac, its load average over one
minute 3.5 to 4.5.

- **Before**: step 3a at `e53e278e` (PR 159).
- **After**: this change on it.

One kernel and one `init.bin`, which this change doesn't touch. Each
build's initramfs was kept and booted from a copy. Four rounds, before
then after, then the order swapped, and four more rounds of `tests/cells`
the other way about. `tests/hello` ran on a line of its own
(`cellshare=2`, no parent: depth 1); the others under init with
`first=1`, a root whose share hangs from init's (depth 2). Every boot
was complete.

| Test | Before | After |
|---|---|---|
| `tests/hello`, synchronous / batched NOP | 1,117 / 1,132 / 1,146 / 1,154 ns, 5 ns | 1,105 / 1,151 / 1,136 / 1,136 ns, 5 ns |
| `tests/cells`, a leaf's spawn at the tree's 10th / 100th / last cell, medians of eight boots | 280.5 / 306 / 338 µs | 311.5 / 304.5 / 359.5 µs |
| `tests/captable`, the clones as the table grew (511 charges) | 2,748 / 2,456 / 2,591 / 2,529 µs | 2,532 / 2,549 / 2,534 / 2,673 µs |
| `tests/captable`, a clone and its drop, best of three | 32.19 / 32.31 / 34.40 / 33.71 ns | 33.06 / 33.53 / 33.98 / 35.62 ns |
| `tests/captable`, a message to itself (one `share_pay`) | 1,170 / 1,221 / 1,273 / 1,245 ns | 1,234 / 1,250 / 1,242 / 1,285 ns |
| `tests/objbench`, 16,384 objects created and written, the commits' time taken out | 1,623 / 1,631 / 1,625 / 1,652 ms | 1,600 / 1,662 / 1,648 / 1,684 ms |

A leaf's spawn ran 235 to 398 µs in the after build's 24 values and
265 to 382 in the before build's. At the 100th cell the medians are the
same, and at the 10th and the last they are 31 and 21 µs apart, in the
middle of both spreads; a spawn makes some tens of charges, at a few
nanoseconds each. The table's growth reads 2,560 µs before and 2,542
after, at the median. A clone of a Memory capability charges nothing
(`sv/cell.c`, `cell_cap_clone`), so its line is a control: it moved
as much as the lines that charge. `objbench` is 99.4 and 101.0 µs an
object at the median, within both spreads.

## What it says

With the tree two deep, the walk costs a few nanoseconds a charge, and
no test here shows it beyond its spread. At the bound a charge and its
check cost about 18 ns together, which a chain of eight shares would
add to every charge of its foot.
