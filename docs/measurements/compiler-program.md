# 2026-12-29, the installed compiler as a program of its own, ms, MiB and bytes

**Building Home takes 0.85 s longer, 2.35 to 3.18 s at the median. Startup,
small builds and cache hits changed by less than their spread, and the
compiler's peak memory by 2 MiB or less.** Before, Clang compiled
the compiler from generated C and linked it into Source, which forked itself
for each build. After, native G compiles it, and init starts it as an
ordinary program with two temporary Spaces. All 48 programs built in the
timed samples have the same bytes on both sides.

## Setup

"Before" is `a3926ca0d`. "After" adds the change to that commit, without the
later fixes to how init drops handles when a start fails. Mac mini
(M4 Pro, 14 cores, 48 GB, macOS 27.0.1, 16 KiB pages), EL0, Linux 7.3.3 with
4 KiB pages, no nesting, network or GPU, and the VM's default CPUs and memory.
The Mac was otherwise nearly idle, with a load average of 3 to 5. Bedrock had
the [reaping counter](../../tests/compiler/rss.c) of the measurement image.

## Builds

Nine rounds alternated the two trees and swapped which went first. The first
round is not counted. Each boot restored the same disk with the source graph
and no builds, then built three programs with `garden src build`, each once as
a miss and once as a hit. Medians in ms. The last column is the median of the
eight paired differences and their range.

| | Before | After | Difference |
|---|---:|---:|---:|
| `garden boot` to its answer | 376 | 371 | −4 (−122 to 46) |
| One-line program, miss | 1,215 | 1,208 | 4 (−86 to 17) |
| Clicker, miss | 1,181 | 1,166 | 9 (−43 to 25) |
| Home, miss | 2,352 | 3,181 | 849 (739 to 926) |
| One-line program, hit | 397 | 400 | −3 (−10 to 25) |
| Clicker, hit | 400 | 394 | −2 (−15 to 9) |
| Home, hit | 461 | 464 | 3 (−11 to 13) |

The compiler's own times, from its `native us` line in two further boots of
each tree, in ms:

| Home | Before | After |
|---|---:|---:|
| Parse | 119, 120 | 271, 268 |
| Check | 497, 501 | 765, 742 |
| Generate code | 350, 347 | 759, 762 |
| Link | 4, 4 | 6, 5 |

Every phase is slower. Most of the added time is inside the compiler, whose
code native G now makes instead of Clang. Starting it adds little.

## Memory

Init now also holds the compiler's 2.1 MiB for the whole boot. That and
Source's own memory were not measured. The highest resident memory of the compiler cell, in MiB, medians of eight.

| | Before | After |
|---|---:|---:|
| One-line program | 46.1 | 46.3 |
| Clicker | 49.0 | 49.4 |
| Home | 120.1 | 118.3 |

Ten Spaces remained after the three builds on both sides. Three of them hold the
three cached programs.

## Sizes

| Bytes | Before | After |
|---|---:|---:|
| Source | 3,416,528 | 1,658,256 |
| Compiler | in Source | 2,158,212 |
| Init | 183,696 | 185,120 |
| Bedrock | 486,224 | 486,464 |
| `loader.cpio`, in Garden.app | 7,521,792 | 7,923,712 |
| `initramfs.cpio`, in a checkout | 164,612,096 | 165,017,088 |

## Repeat

```sh
python3 -Bu tests/compiler/measure.py
```

It times misses and hits of eight programs on one tree. The paired figures
came from a private driver that ran the same boots on two trees in turn.
[The job test](../../tests/compiler/jobs.py) checks what jobs leave behind.
