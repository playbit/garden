# 2026-12-29, programs shared between worktrees, seconds, VM boots and bytes

**A second worktree gets all 370 programs in 9.5 and 11.6 s and boots no
compiler.** Without the [shared programs](../source-build.md#programs-shared-between-worktrees)
it took 30.8 and 52.3 s and one VM. A run with nothing to do takes under a
second instead of 7 to 8. Two whole builds at once finish sooner than one
after the other, at the same CPU and one GiB more.

## Setup

M5 Max (Mac17,7, 18 CPUs, 128 GiB, macOS 27.2, 16 KiB pages), minimal
compiler VM with Garden Linux 7.3.3 and 4 KiB pages, eight jobs. Other
work kept the load average between 130 and 180, so read the wall times as
ranges. CPU, boots and sizes repeat. Every `main` of `src/`, 370 programs, in one
run of `tools/programs.py`. "Before" is that script of `43352a1fb`, "shared" the one
with this change, both with the compiler at `65dbf1a2b`, which
[prepares source in G](current/source-preparation.md).

Host CPU is that of the script and all it started and waited for. VM CPU and
peak footprint were sampled every 50 ms from the VM's process. The second
worktree has a checkout, a `src` and an output directory of its own.

## One build

Two runs of each, the second set in the other order.

| | Wall, s | Host CPU, s | VM CPU, s | VM boots | VM peak, MiB | Cache growth, MiB |
|---|---:|---:|---:|---:|---:|---:|
| Clean, before | 27.6, 28.2 | 81, 74 | 62, 60 | 1 | 1,092, 1,099 | |
| Clean, shared | 32.3, 64.2 | 76, 97 | 61, 65 | 1 | 1,106, 1,071 | 98.7 |
| Unchanged, before | 7.2, 8.3 | 70, 66 | 0 | 0 | 0 | |
| Unchanged, shared | 0.65, 0.93 | 1.1, 1.2 | 0 | 0 | 0 | 0 |
| Second worktree, before | 30.8, 52.3 | 83, 88 | 71, 65 | 1 | 1,093, 1,064 | |
| Second worktree, shared | 9.5, 11.6 | 69, 70 | 0 | 0 | 0 | 0 |
| Edit in one test, before | 7.7, 9.6 | 72, 69 | 0.5, 0.6 | 1 | 169, 176 | |
| Edit in one test, shared | 1.9, 2.3 | 2.2, 2.2 | 0.6, 0.6 | 1 | 167, 171 | 0.1 |
| Comment in `std.base58`, shared | 12.0, 16.9 | 17, 19 | 29, 29 | 1 | 1,163, 1,151 | 31.9 |

The second worktree took 370 of 370 programs from the cache. Its host CPU is
one `lang check` a program, each of which reads the whole tree. `lang sources`
reads it once and hashes all 370 in 0.4 CPU seconds, so an unchanged
program needs no check.

The comment is the price of an exact key. 38 programs reach it and are
compiled again, once for all worktrees. Before, their code hash skipped
them. That hash also skips a renamed persistent type, whose name the binary holds.

The key's source hash was the root hash that the compiler is sent, for all 370.

## Two builds

Two trees whose every `main` differs, so nothing is shared. Seconds until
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
