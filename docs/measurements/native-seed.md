# 2026-12-27, batch builds in the minimal compiler VM, seconds and MiB

**A batch of one builds Hello in 2.17 s and Home in 4.43 s at the median,
VM start included. The 359 roots of `src/` took 37.6 s with one job and
10.9 s with eight: 350 built and nine were refused.** The Mac was under
heavy load, which the ranges below show.

## Setup

Garden `e03969ef4` on a Mac mini (M4 Pro, 14 cores, 48 GB, macOS 27.2, 16 KiB
pages). EL0, Linux 7.3.3 with 4 KiB pages, no nesting or network, and an
empty disk for each run.
The VM had as many vCPUs as jobs, and 1,536 MiB for each job but at
least 2,048. The load average was 89 at the start and 73 at the end,
with two CI workers running.

## Time

`python3 tools/native-build.py --tree src --out DIR --jobs N --log LOG ROOT...`.
The three single programs ran in turn five times, then the three job
counts in turn three times. Nothing is cached between runs. Batch is the
batch cell's life in the VM, from Bedrock's `cell 0: exit` line in the
log. Medians and ranges in seconds.

| Roots | Jobs | Runs | Whole command | Batch |
|---|---:|---:|---:|---:|
| `tests.hello.main` | 1 | 5 | 2.17 (1.78–2.82) | 0.12 (0.01–0.35) |
| `sys.compiler.guest.compile_job` | 1 | 5 | 3.14 (2.65–3.65) | 0.94 (0.85–1.59) |
| `sys.home.main` | 1 | 5 | 4.43 (3.74–4.72) | 2.28 (1.65–2.72) |
| All 359, nine refused | 1 | 3 | 37.59 (30.10–51.97) | 35.69 (28.49–49.63) |
| All 359, nine refused | 4 | 3 | 14.53 (11.14–32.14) | 12.69 (9.44–29.61) |
| All 359, nine refused | 8 | 3 | 10.91 (10.41–29.19) | 9.20 (8.76–27.11) |

About 2 s of each command is outside the batch. Freezing Home's source
on the Mac alone took 1.32 s (1.31–1.34, five runs). Four and
eight jobs differ by less than their spread here.

## Memory

One Home needs over 1,536 MiB, which the default gave each job beyond the
first. It failed at that size at `e03969ef4` and at `8df4d0a0d`, a later
merge of main that ran the first table. `18b5e7431` raised the default to
2,048 MiB for each job and ran the second.

| VM for one `sys.home.main` | Result |
|---:|---|
| 1,536 | out of memory |
| 1,792 | built |
| 2,048 | built |

The eight programs with the largest binaries, three runs of each:

| Jobs | VM | Built |
|---:|---:|---:|
| 2 | 3,072 | 1 of 3 |
| 2 | 4,096 | 3 of 3 |
| 4 | 8,192 | 3 of 3 |
| 8 | 16,384 | 3 of 3 |

Each run that did not build ended with status 2 and named the shortage.
