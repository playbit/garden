# 2026-12-02, host test time with a lighter G compiler and batched fixtures

On December 2, 2026, GitHub Actions ran all variants on `pbmini2-garden-1`,
an M4 Pro Mac mini with 14 logical CPUs. Times are wall seconds for
`gmake -j14 test-host test-lang-docs`. Each sample used a fresh checkout,
the normal machine-wide blob cache and the same tools. As in CI, building
`_build/lang` and checking formatting finished before timing started.

| Host compiler and fixture harness | Round 1 | Round 2 | Round 3 | Median |
|---|---:|---:|---:|---:|
| Original, ASan + UBSan | 36.20 | 33.25 | 33.83 | 33.83 |
| UBSan only | 28.36 | 23.71 | 24.92 | 24.92 |
| UBSan only, batched fixtures | 23.66 | 23.80 | 31.17 | 23.80 |

All three experimental builds used `-O1 -g` and the reporting UBSan runtime. Removing ASan from the CLI saved 8.90 s
between medians. Together the changes saved 10.03 s (30%). The order
rotated in each round on this shared machine. The baseline was `2143532`
and the batched revision was `545c42a`.
[Three-way Actions benchmark](https://github.com/playbit/garden/actions/runs/46966441720/job/143768609915)

A second job on the same runner compared the two harnesses with the same
UBSan-only compiler at `c4fef94`. Each adjacent pair used both harnesses,
with each running first twice. Fixture time starts when make announces
`test _build/lang` and ends at the 924th passed check.

| Pair | Whole step, direct | Whole step, batch | Fixtures, direct | Fixtures, batch |
|---|---:|---:|---:|---:|
| 1 | 31.88 | 25.29 | 18.17 | 13.90 |
| 2 | 28.83 | 35.85 | 15.24 | 15.69 |
| 3 | 25.78 | 23.88 | 12.85 | 12.05 |
| 4 | 23.75 | 23.56 | 11.35 | 11.65 |

Batching saved a median 1.04 s per pair for the whole step and 0.25 s
for the fixture suite. The whole-step differences ranged from 7.02 s
slower to 6.60 s faster. On this shared runner the data support a larger
gain from the compiler flags and a less predictable gain from batching.
[Paired Actions benchmark](https://github.com/playbit/garden/actions/runs/46967958513/job/143774190272)

The standalone program fixtures, tree expectations and source read-back
checks issue 1,257 file-based compiler commands. In the batching experiment, 14 workers for
each of those three groups started the compiler 42 times and forked one
isolated child per command. Garden kept the original direct CLI harness
and switched `_build/lang` to trapping UBSan after these measurements. The source-graph round trip still exercises
the regular CLI on the full tree. Native tests remain separate. The C
unit test build retains `-O1 -g -fsanitize=address,undefined`.

Every timed sample passed 924 language fixture checks and 19 documentation
checks. Within each experiment, all 130 generated fixture C files and
both object manifests matched the baseline byte for byte. All 208 guest
ELF paths and all 16 top-level build and test stamp names matched.

With direct fixture calls and trapping UBSan (`ee75bce`), the normal PR job
on `pbmini2-garden-2` recorded 31 s for `Run host tests`. This is a single
Actions step timing. [Trap-mode CI run](https://github.com/playbit/garden/actions/runs/46972357554/job/143790267853)
