# 2026-12-29, a compiler's result read in place, ms, MiB and bytes

**Source checks a build's result without copying it and hashes it once. From
the end of the compiler to a checked Home, 3.5 ms became 1.5 ms at the median.** That is
too little to see in a whole build, which takes seconds.
Before, Source copied the binary into its build buffer, hashed it, and
hashed it again to check its own digest. After, it maps the compiler's
Memory, hashes it there and checks it there.

## Setup

"Before" is `apps/source.c` and `apps/source_native.h` of `402b540be`. "After"
is this change. Everything else in the two trees is the same, the compiler
included. Mac mini (M4 Pro, 14 cores, 48 GB, macOS 27.0.1, 16 KiB pages), EL0,
Linux 7.3.3 with 4 KiB pages, no nesting, network or GPU, and the VM's default
CPUs and memory. Other people's builds and tests ran on it, with a load
average of 107 to 162. The two trees therefore took turns and swapped which went first,
and the first of nine rounds is not counted. Each boot restored the same disk
with the source graph and no builds.

## In Source

Temporary marks in both trees, in µs, median and range of eight. "Checked" runs from
the compiler's clean exit and its answer being there to the end of Source's
checks. "Answered" runs from there until Source has given init the last piece of
the binary, which still goes through a buffer of 1 MiB.

| | Before | After |
|---|---:|---:|
| Hello, 72,380 bytes, checked | 177 (119 to 581) | 99 (48 to 119) |
| Hello, answered | 200 (74 to 1,084) | 145 (78 to 231) |
| Home, 2,428,188 bytes, checked | 3,456 (2,442 to 4,476) | 1,503 (955 to 2,209) |
| Home, answered | 3,624 (2,057 to 11,909) | 2,572 (1,936 to 3,375) |

| Bytes of Home, before init has it | Before | After |
|---|---:|---:|
| Copied into the build buffer | 2,428,188 | 0 |
| Hashed | 4,856,376 | 2,428,188 |
| Copied for init | 2,428,188 | 2,428,188 |

The answer's code is the same on both sides. Its ranges overlap, so the
difference there is not a claim.

## Whole builds and memory

Unmarked trees, medians of eight, with the median of the paired differences
and their range. All 48 programs built have the same bytes on both sides.

| ms | Before | After | Difference |
|---|---:|---:|---:|
| Clicker, miss | 1,393 | 1,443 | 65 (−253 to 442) |
| Home, miss | 4,799 | 4,985 | 152 (−556 to 659) |
| Home, hit | 564 | 563 | −22 (−153 to 56) |

These show only that nothing large changed. The load moved single builds by
hundreds of milliseconds.

The compiler cell's highest resident memory, which is the peak of a build,
is the same: 118.2 MiB for Home and 49.0 MiB for Clicker on both sides.
The result's Memory now lives until init has the binary, up to 4 MiB for some
milliseconds after the compiler's own memory is gone. Source holds
260.0 MiB after a build on both sides.

[The job test](../../tests/compiler/jobs.py) checks that no job leaves a result behind.
