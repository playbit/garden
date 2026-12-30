# 2026-12-30, many programs checked from one reading, seconds

**Checking 371 programs takes 6.5 to 6.9 CPU seconds instead of 56 to 57.** A
second worktree that takes all its programs from the
[shared ones](program-cache.md) now needs 7.5 CPU seconds, down from 57 to
58, and 5.6 and 7.0 s instead of 19.4 and 19.0.

`lang check` of one program read and parsed all of `src/` for each. A lone
check of `tests.hello.main` is 0.15 s of user time, as long as `lang mains`,
which only reads. `lang check src out/ name...` reads once and checks each
program in a [child of its own](../lang.md#reading-and-checking).

## Setup

M5 Max (Mac17,7, 18 CPUs, 128 GiB, macOS 27.2, 16 KiB pages). Other work
kept the load average between 120 and 190, so read the wall times as ranges.
CPU is that of the command and all it started and waited for.

## The checks alone

Every `main` of `src/`, a definition that is no program and a name without a
definition, 373 in all. One process each ran 18 at a time from Python.

| | Wall, s | CPU, s |
|---|---:|---:|
| A process and a reading each | 13.0, 12.2 | 55.6, 57.2 |
| One reading, two orders | 2.9 to 3.1 | 6.5 to 6.9 |

Status, requirements and diagnostics were the same bytes for all 373, in the
order of the tree and in a random one.

## `tools/programs.py`

369 programs. Left out are `tests.own_window`, which the G compiler refuses, and
`sys.garden`, which needs a generated file. Two sets in opposite orders, with a
clone of the tree for each version. The first set ended before the
comment and the edit, which have one run each.
"Before" is [#1004](https://github.com/playbit/garden/pull/1004) with main at
`19e61255f`. Host CPU leaves out the compiler VM.

| | Wall before, s | Wall after, s | Host CPU before, s | Host CPU after, s |
|---|---:|---:|---:|---:|
| Second worktree, all shared | 19.4, 19.0 | 5.6, 7.0 | 58.3, 56.8 | 7.5, 7.5 |
| Clean, one VM | 127, 142 | 97, 103 | 60.3, 57.4 | 8.5, 8.2 |
| Comment in `std.base58`, 37 stale | 41.6 | 56.1 | 9.1 | 4.4 |
| Edit in one test | 5.4 | 6.6 | 1.3 | 1.4 |
| Unchanged | 2.3, 2.0 | 2.5, 2.9 | 1.0, 1.0 | 1.0, 1.0 |

The wall time of the rows with a VM is mostly the VM's, on a Mac with ten times
more work than CPUs. An unchanged tree checks nothing, so it gains nothing.
