# 2027-01-01, replica checks shared between worktrees, CPU seconds, seconds and processes

**A second worktree takes the two replica checks from the first for 0.2 s of CPU,
in place of 1,768 s.** They were four fifths of the CPU of `gmake test-host`, and each
worktree ran them in up to 16 processes that make's `-j` does not count.

## Setup

M5 Max (Mac17,7, 18 CPUs, 128 GiB, macOS 27.3, 16 KiB pages), GNU make 4.4.1. About a
dozen agents worked on the same Mac. Their load average was 85 to 155, and 63 to 95 after the
merge below, so read wall times as ranges. Nothing of ours ran on an idle Mac. At most ten jobs of this measurement
ran at once. Main `82adc8abd`. No guest code changed.

## What ran at once

`ps` every two seconds for four minutes, before the change. 96 processes wanted a CPU at the
median, 175 at most.

| | CPU |
|---|---:|
| Garden VMs, tests and builds | 33 % |
| one fuzzer, started by hand | 13 % |
| macOS | 10 % |
| clang, lld | 6 % |
| swiftc | 4 % |
| `lang check`, all worktrees | 1.7 % |
| replica checks, two worktrees | 1.6 % |

The rest is many small things. This change touches only the last row, and leaves the other
98 %. The replica
checks got little CPU because they ran at `nice` 15. They were a third of the
processes that waited for one, and had run for 75 minutes. Both did the same check.
At another moment three worktrees ran it.

| Pool | Processes | Counted by make's `-j` |
|---|---|---|
| `replicas check`, `replicas-small check` | up to 8 each, half the CPUs | no |
| `lang/test.sh` | one a CPU, or `GARDEN_TEST_JOBS` | no |
| `lang check` of many programs | one a CPU, for some seconds | no |
| `tools/programs.py` | a VM with up to 8 CPUs, two for each person | no |
| `tools/native-build.py` by itself | a VM with 4 CPUs unless told | no |
| `linux/build.sh`, if the prebuilt kernel is not used | one a CPU | no |
| `swiftc`, for the two Mac programs | its own | no |
| `tests/compiler/batch.py` and 14 other drivers | a VM for each of several cases | no |

## What a build repeats

| | CPU, s |
|---|---:|
| `gmake -j2` after a merge of main, all but the G tests | 73 |
| of it `garden` and `GardenVM` in Swift | 49 |
| of it `_build/lang` | 11 |
| the two replica checks | 1,768 |
| all other host tests, with their builds, `-j2` and `GARDEN_TEST_JOBS=2` | about 450 |

18 worktrees had built the explorer, from five different sources. 11 had the same one.

## Four ways to run two checks

Two trees check the same three scenarios at once, with four processes each. Meanwhile one
comment changes in `tests.hello.main` and `tools/programs.py` builds it, twice. Five rounds, arms
in turn. Medians and ranges, load 85 to 111.

| | Both done, s | CPU, s | The small edit, s |
|---|---:|---:|---:|
| As before | 9.7 (9.0–10.3) | 56.6 (47.8–58.0) | 2.00 (0.99–6.98) |
| Two processes each | 13.9 (12.2–15.8) | 49.1 (47.3–55.3) | 1.21 (0.86–2.20) |
| One check at a time on the Mac | 14.7 (13.3–17.3) | 49.5 (47.3–51.4) | 1.24 (0.85–1.91) |
| One check, whose pass the other takes | 7.0 (6.7–8.2) | 26.4 (24.0–28.9) | 1.15 (0.68–1.31) |

The CPU includes the edits' host side, and not their VMs. The edit's
median was lower in all three, but the ranges overlap. Both limits took about half again as
long for the checks. Sharing was the soonest in every round. So there is no limit for checks
that differ. It would be worth its wait if they often ran together.

## The whole checks

Two trees ran `gmake _build/replicas.ok _build/replicas-small.ok` at once. One was a clone with
nothing built. CPU seconds of each step, at `nice` 5 and a load of 100 to 145.

| | This tree | The clone |
|---|---:|---:|
| Build the compiler and both explorers | 21.5 | 21.4 |
| `replicas check` | 1,154.3 | waited, 0.1 |
| `replicas explore 1 1000` | 66.8 | waited, 0.0 |
| `replicas-small check` | waited, 0.1 | 458.7 |
| `replicas-small explore 1 1000` | 88.0 | waited, 0.1 |

Both were done after 1,238 s. Both explorers had the same bytes in the two trees. A check that
has passed answers in 0.06 s.

After a merge of main `cd2a74b4c`, which changed the explorer and has 1,250 seeds, the clone ran all
four alone at normal priority for 1,995 s of CPU: 1,283, 77, 533 and 102. The first took 220 s. The
load was lower too, so this does not say what the priority did.

Each explorer process needs 12 MiB. Memory was not short, with 91 % free.

## Priority

The same scenarios, `copy_arrives` and `copied_apart`, took 1.1 and 1.6 s at normal priority, and
12.7 and 25.2 s at `nice` 15, at a load of 126 to 146. zsh adds 5 to what `&` starts, once for
each script within another.

Not measured: an idle Mac, another number of CPUs, and CI, which has the
shared programs off and runs as before.
