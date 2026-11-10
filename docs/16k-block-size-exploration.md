# 16 KiB blocks and pages: what was measured, and the conclusion

Reference for the question "should the block (2 MiB), the host kernel's
page (4 KiB) or the cell's page (4 KiB) be 16 KiB?" Measured 2026-11-09
on an Apple M5 Max (macOS 27.2), the Garden image nested under
Virtualization.framework, Linux 7.3.3, four vCPUs. Nothing was measured
on the Pi. The raw numbers are in docs/measurements.md under 2026-11-09
("16 KiB pages", "K5 steps 2 to 4") and in the branches below.

Conclusion: **keep the 2 MiB block, the 4 KiB kernel and transparent
huge pages on the Mac.** K5 (docs/revisions.md, on main since
`ebbc98f`) already makes a commit cost the pages that changed. A 16 KiB
kernel page, a 16 KiB block, or both, is slower on every number under
nested virtualization, because a stage-2 fault costs about 30 µs there
whatever its size and the only thing that cuts the count is a 2 MiB
mapping, which only the 4 KiB kernel's huge page gives a 2 MiB window.
Revisit only with native numbers from a Pi 5, whose kernel uses 16 KiB
pages anyway, or if K5's shadow copies show up in a real workload.

## What was built and where

| what | git | state |
|---|---|---|
| baseline | main at `6520185` | K4 done, K5 not yet |
| prototype: store format with 16 KiB pages inside the 2 MiB block, dirt per page from KVM's dirty log | branch `claude/block-page-size-optimization-1958c8` at `3e41fc7` (PR 30 landed its measurements only) | measured, not landed |
| the same `sv` on a 16 KiB kernel | the same, `CONFIG_ARM64_16K_PAGES=y` | measured |
| "16 KiB everywhere" (host page, cell page, block, extent; a 32 MiB chunk as the unit of mapping; a map tree per space) | specification at `5be22af` and step 1 at `f99bcf2` on branch `claude/p1-sixteen` (PRs 31 and 34, closed); step 2 unfinished at `dad42c4` | stopped after step 1 |
| K5: 4 KiB page revisions inside the 2 MiB block, changed pages found by a shadow copy | main at `ebbc98f` (PR 33) | landed |

## Facts about the mechanisms

Read from the Linux 7.3.3 source (`arch/arm64/kvm/mmu.c`,
`virt/kvm/kvm_main.c`) and from the cell's ID registers (`apps/idregs`).

- A VM has 32,767 memslots (`KVM_USER_MEM_SLOTS`). A window is one
  memslot per block, so **16 KiB cannot be the unit of mapping** under
  that design; the memslot would have to become a larger run.
- **KVM maps a huge page at stage 2 only at its kernel's PMD size**
  (`transparent_hugepage_adjust`): 2 MiB on a 4 KiB kernel, 32 MiB on a
  16 KiB one. A 2 MiB memslot on a 16 KiB kernel is always page-mapped,
  whatever `thp_anon=` says. RAM and Memory objects get 32 MiB mappings
  on a 16 KiB kernel with 32 MiB-aligned allocations and
  `thp_anon=32M:always`.
- **A stage-2 fault costs about 30 µs under the nested host whatever
  its size**; a cell's own stage-1 page-in costs 130 to 150 ns. A cell
  sees `ID_AA64MMFR1_EL1.HAFDBS` = 0 (no hardware dirty bits) and
  `ID_AA64MMFR0_EL1.TGran16` = 1, `TGran64` unsupported.
- **The dirty log forces page mappings** and `KVM_GET_DIRTY_LOG`
  re-protects the pages it reports; a log read before its memslot is
  deleted loses pages another core writes in between (seen under
  `apps/race`: 503 of 512). Moving the memslot first (`KVM_MR_MOVE`
  keeps the bitmap and unmaps under the MMU lock) closes it.
- `sv` runs unchanged on a 16 KiB kernel: its memslots and ELF segments
  are 64 KiB aligned.

## The kernel page size, page against page

`apps/bench` fills, today's `sv`, the mapping size KVM gives a window.

| the Garden kernel | a window's stage-2 mapping | fill 64 MiB, a space | fill 64 MiB, a Memory object | fill 512 MiB |
|---|---|---|---|---|
| 4 KiB pages, huge pages off | 4 KiB | 522 ms | 472 ms | 3.69 s |
| 16 KiB pages, huge pages on or off | 16 KiB | 134 to 139 ms | 146 ms | 1.06 to 1.11 s |
| 4 KiB pages, 2 MiB huge pages (main) | 2 MiB | 28 ms | 38 ms | 0.21 to 0.23 s |
| 16 KiB pages, 32 MiB huge pages, 32 MiB-aligned allocations | 32 MiB for RAM and Memory objects, 16 KiB for a window | 141 ms | 42 ms | 1.07 s |

A 16 KiB page fills 3.8 times faster than a 4 KiB page and a 2 MiB
block 4.8 times faster again. Steady state follows the mapping size
too: `apps/kvbench`'s scan of 11,002 entries is 461 µs with 2 MiB
mappings and 865 µs with 16 KiB ones; `apps/kvbench`'s 100 MiB load is
85 ms against 279, its compaction 62 ms against 318.

## The commit's cost, the four ways it was made cheap

`apps/bench`, `COMMIT` of 1 block with one word changed, and the fill
that each way costs.

| | 1-block commit, no `SYNC` | bytes written | fill 64 MiB, a space | `apps/kvbench`, 1,000 small transactions |
|---|---|---|---|---|
| 2 MiB revisions (baseline `6520185`) | 1.6 ms | 2 MiB | 28 ms | 10 ms |
| 16 KiB pages in the block, written whole (the prototype's format alone) | 1.7 to 1.8 ms | 2 MiB + a map | 25 to 28 ms | 10 ms |
| the prototype: 16 KiB pages, dirt from the dirty log, 4 KiB kernel | 0.53 to 0.58 ms | 32 KiB | 455 to 461 ms | 100 ms |
| the prototype on the 16 KiB kernel | 0.48 to 0.55 ms | 32 KiB | 129 to 132 ms | 47 ms |
| K5 on main (`ebbc98f`): 4 KiB pages, a shadow copy per dirty block | 0.39 to 0.42 ms | 24 KiB | 44 to 68 ms | (`apps/kvtbench` 95 µs a transaction) |

The dirty log is a stage-2 fault per host page of every open window:
free on a 16 KiB kernel, which page-maps the window anyway, and sixteen
times a fill's time on the 4 KiB kernel. K5's shadow costs a 2 MiB copy
and compare per dirty block, about 60 to 100 µs on a warm pool unit,
and keeps the 2 MiB mapping.

## "16 KiB everywhere", step 1 alone (`f99bcf2`)

The kernel at 16 KiB pages with huge pages off and nothing else: a
regression by design, the price paid before any gain.

| | main (4 KiB kernel, huge pages) | step 1 |
|---|---|---|
| fill 64 MiB, a space | 28 to 30 ms | 134 to 139 ms |
| `COMMIT` of 1 block, no `SYNC` | 1.6 ms | 1.5 to 2.2 ms |
| `COMMIT` of 32 blocks, no `SYNC` | 49 to 50 ms | 72 to 75 ms |
| `apps/board`, one boot | 136 to 174 ms | 269 to 275 ms |
| the compositor's first composite into a buffer | about 3 ms | 9.3 ms |
| `apps/hello`, sync round trip | 30.9 µs | 30.5 µs |

What the rest of it would have bought, had it been finished: one size
with no dependence on huge pages or on KVM's PMD size, dirt per 16 KiB
page from the host at no cost beyond the fault the 16 KiB kernel pays
anyway, finer units for forks and the replicator, 16 KiB messages. The
specification is at `5be22af` on `claude/p1-sixteen`.

## On the Pi

A Pi 5 is not nested, a stage-2 fault is a microsecond or two, and
Raspberry Pi OS's kernel uses 16 KiB pages, so Garden runs there in the
"16 KiB pages" row of the first table at a fraction of its penalty. The
32 MiB alignment with `thp_anon=32M:always` is the one cheap gain to
measure there for RAM and Memory objects.
