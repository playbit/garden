# 2026-12-27, a data stack charged for the page tables it can need, MiB and ns

**A Garden can build its desktop from source with 1,248 MiB, where it took
2,448.** An installed Garden has 2,048, so it could not since the desktop's
source grew.

Bedrock charged each live 4 KiB page of a [data stack](../stacks.md#7-the-bedrock-boundary)
16 KiB besides its RAM, as if the page were alone in a mapping and in three
page tables. The native compiler had 149 MiB in its stacks when a build at
2,416 MiB failed, and was charged some 600 MiB for them. The charge is now 512
bytes a page, and 4 KiB for each page table that the stacks can need.

*Before* is `5f0aaab5d`, *after* the branch that carries this entry. Both ran
on an M4 Pro Mac mini in Garden VMs with four vCPUs, 4 KiB Linux pages, 16 KiB
Mac pages and no nesting, 2,048 MiB unless a table says otherwise. The kernel
is the same in both.

## Memory to stage a desktop

The least `mem=`, in steps of 16 MiB, with which Source stages the program from
a fresh import of `src/`. The disk starts empty and only the gateway and
Source run beside init.

| Program | Before | After |
|---|---:|---:|
| Home's drawings, `sys.home.drawings`, as the desktop | 2,448 | 1,248 |
| `sys.garden.main` | 2,432 | 1,248 |

## What a stack gets of a share

`tests/runaway` fills one stack until Bedrock refuses a page. Its share is
half of a 2,048 MiB Garden.

| | Before | After |
|---|---:|---:|
| Bytes in the stack at the refusal | 185,155,584 | 819,355,648 |

## The charge and the kernel's tables

A diagnostic build printed Linux's `VmPTE` of the cell and its count of
mappings beside the tables Bedrock charged, each time a cell's stack pages
doubled. `VmPTE` counts every table of the cell, 36 KiB of them before its
first stack page. These are the differences between two such lines.

| Test | Stack pages | Tables charged | Tables in `VmPTE` | Mappings at the end |
|---|---:|---:|---:|---:|
| `held_stacks`, one page in each of 8 more stacks | 8 → 16 | +16 | +17 | 24 |
| `live_tails`, values over the remains of larger ones | 291 → 5,205 | +9 | +9 | 273 |
| `co_tail`, a stack of 96 MiB | 1,521 → 24,516 | +45 | +45 | 412 |
| `runaway`, a stack that fills | 65,536 → 131,072 | +128 | +256 | 265 |

The tables in `runaway` that are not charged map the same RAM where the cell
sees it as RAM, 8 bytes for each page. They fit in the 512 bytes that each page
is charged for its record: a page alone in its mapping needs about 350.

## tests/hello and the first MiB of a stack

Eight pairs of boots with `incognito=1`, the order swapped each time, while
nothing else of this work ran. *After* also has what `main` gained up to
`c6b0173b9`. Medians and ranges.

| | Before | After |
|---|---:|---:|
| Synchronous NOP, ns | 1,196 (1,177–1,207) | 1,206 (1,188–1,257) |
| Batched NOP, ns | 6 (6–6) | 6 (6–7) |
| A fresh stack's first MiB, µs | 146 (139–165) | 150 (141–159) |
| Another MiB, µs | 100 (80–133) | 91 (79–102) |

The trim of 16 MiB in `tests/stack` had medians of 118 and 173 µs in these
boots. Twenty more of each build gave 151 (108–250) and 144 (112–272), so that
difference was noise.

## Checks of the count

The ring's host test compares the charge with the tables that the live grants
need, after every operation of its random streams, and walks full, scattered,
cut and full-share stacks. Eleven planted mistakes in the count each fail it.

