# 2026-12-29, what a batch repeats for each program, bytes and milliseconds

**A batch reads the source and binds each definition once. Until this change
it copied 661,523 bytes of target page and objects into every program's
request, 243 MB for the 368 programs of `src/`. Now all jobs read one copy.
Build time stayed within the noise.**

## Setup

Garden `b5d00ee01`, from the branch of
https://github.com/playbit/garden/pull/972, and the same with the change, on an Apple M5 Max (Mac17,7,
18 logical CPUs, macOS 27.2, 16 KiB pages). EL0, Linux 7.3.3 with 4 KiB
pages, no nesting or network, and an empty disk for each run. The load average
was between 100 and 180, from other builds on the Mac. Read the pairs, not the
absolute times.

## Bytes

Count with the records that
[`prepare.py`](../../tests/compiler/prepare.py) receives for every program
that `lang mains src` lists.

| For 368 programs | Sent to the VM | Written for the compiler cells |
|---|---:|---:|
| Source files | 7.27 MB, once | |
| Records | | 115.2 MB in 300,762 objects |
| The same records without repeats | | 13.7 MB in 27,635 objects |
| Page and objects, before | 0.66 MB, once | 243.4 MB |
| Page and objects, after | 0.66 MB, once | 0.66 MB |

The records repeat because each program compiles in a cell of its own, from
its own closed set. No record is in every program.

## Time in the guest

92 programs with six jobs, timers around each stage of the reader, before the
change. The jobs' own times are sums over the 92 compiler cells.

| Stage | ms |
|---|---:|
| Read the tree, once | 2,064 |
| Bind and write each definition reached, once | 5,885 |
| Create the requests | 398 |
| Copy records into them | 89 |
| Copy the page and objects into them | 135 |
| Compiler cells: parse / check / code / link | 15,018 / 55,871 / 65,418 / 1,050 |

Preparing all 370 programs of `b5d00ee01`'s tree twice in one batch took 7.14
and 6.43 s, and once 7.17 and 6.27 s. So the second pass, with every
definition already bound, costs next to nothing.

## Whole command

All 370 programs in four parts at the same time, four jobs each, once per side. Every
binary was the same on both sides.

| Part | Before, s | After, s |
|---|---:|---:|
| 1, 93 programs | 24.1 | 22.8 |
| 2, 93 programs | 21.9 | 23.2 |
| 3, 92 programs | 20.5 | 19.7 |
| 4, 92 programs | 18.3 | 18.4 |
