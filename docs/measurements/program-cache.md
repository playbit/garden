# 2026-12-29, programs shared between worktrees, seconds, VM boots and bytes

**A second worktree gets all 369 programs in 8.2 and 8.6 s and boots no
compiler.** Without the [shared programs](../source-build.md#programs-shared-between-worktrees)
it took 69.6 and 39.1 s and one VM. A run with nothing to do takes 0.8 s
instead of 9 to 12. Two whole builds at once finish sooner than one after
the other, for one GiB more and no more CPU.

## Setup

M5 Max (Mac17,7, 18 CPUs, 128 GiB, macOS 27.2, 16 KiB pages), minimal
compiler VM with Garden Linux 7.3.3 and 4 KiB pages, eight jobs. Other
work kept the load average between 120 and 180, so read the wall times as
ranges. Boots and sizes repeat, and the CPU of one build within a tenth.
"Before" is `tools/programs.py` of `025d20d3a`, "shared" that of `156e6281d`,
both with the compiler of the latter.

Every `main` of `src/` in one run, 369 programs. `tests.own_window` is left out:
the G compiler refuses it with either script, so each run would try it again.

Host CPU is that of the script and all it started and waited for. VM CPU and
peak footprint were sampled every 50 ms from the VM's process. The second
worktree has a checkout, a `src` and an output directory of its own.

## One build

Two runs of each, the second set in the other order.

| | Wall, s | Host CPU, s | VM CPU, s | VM boots | VM peak, MiB | Cache growth, MiB |
|---|---:|---:|---:|---:|---:|---:|
| Clean, before | 39.5, 39.9 | 83, 81 | 61, 61 | 1 | 1,095, 1,093 | |
| Clean, shared | 33.4, 43.0 | 79, 83 | 59, 61 | 1 | 1,078, 1,057 | 98.6 |
| Unchanged, before | 11.6, 8.9 | 64, 67 | 0 | 0 | 0 | |
| Unchanged, shared | 0.80, 0.81 | 1.2, 1.3 | 0 | 0 | 0 | 0 |
| Second worktree, before | 69.6, 39.1 | 92, 82 | 61, 61 | 1 | 1,062, 1,106 | |
| Second worktree, shared | 8.2, 8.6 | 68, 69 | 0 | 0 | 0 | 0 |
| Edit in one test, before | 9.0, 9.3 | 64, 66 | 0.5, 0.6 | 1 | 170, 175 | |
| Edit in one test, shared | 2.0, 2.0 | 2.1, 2.0 | 0.6, 0.6 | 1 | 169, 168 | 0.1 |
| Comment in `std.base58`, shared | 14.1, 13.8 | 17, 17 | 28, 28 | 1 | 1,133, 1,161 | 31.9 |

The second worktree took 369 of 369 programs from the cache. Its host CPU is
one `lang check` a program, each of which reads the whole tree. `lang sources`
reads it once and hashes them all in 0.4 CPU seconds, so an unchanged
program needs no check.

The comment is the price of an exact key. 38 programs reach it and are
compiled again, once for all worktrees. Before, their code hash skipped
them. That hash also skips a renamed persistent type, whose name the binary holds.

The key's source hash was the root hash of the records that the C freezer
makes, for all 370 programs.

## Two builds

At `e0d714b78`. Two trees whose every `main` differs, so nothing is shared. Seconds until
the first and until both were done, with one turn for both and with none.
Host CPU includes 740 checks. Each VM peaked between 1,016 and 1,099 MiB,
so two at once took about 2.1 GiB.

| Round, order | One at a time: first, both | CPU, host + VM | At once: first, both | CPU, host + VM |
|---|---:|---:|---:|---:|
| 1, one first | 221, 342 | 283 + 142 | 116, 120 | 221 + 136 |
| 2, two first | 53, 87 | 192 + 123 | 82, 82 | 199 + 128 |
| 3, one first | 59, 95 | 189 + 122 | 57, 58 | 164 + 119 |

A second VM found CPUs that one with eight jobs leaves. On a loaded Mac it
also gets a second share of them. Two turns are the limit. More were not
measured, and neither was an idle Mac or one with less memory.
