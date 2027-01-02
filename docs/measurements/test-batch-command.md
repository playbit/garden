# 2027-01-01, tools/test-batch.py, nine and 62 tests compiled and run elsewhere

`tools/test-batch.py` is the [supervisor of the earlier comparison](combined-test-batch.md)
made into a command, with workers that several checkouts share. On an M4 Pro
over ssh nine tests took 7.7 s with a boot and an empty worker, 5.1 s with
nothing to compile and 6.2 s after an edit. All 62 eligible tests took 43 s.
The developer's Mac spent 0.6 s of CPU on nine tests and 2.5 s on 62.

These are not comparable with the earlier table: this Mac had a load of 88 to
96, and half or more of each time is its own work and ssh. Nothing here shows that the
command is faster than a local run. It shows what the local machine is spared.

## What ran

- **Here** is the [M5 Max](README.md#the-usual-machine), macOS 27.3. Its CPU
  seconds include `git`, `lang` and `ssh`, by `getrusage` of ended children.
- **There** is an M4 Pro on Wi-Fi, macOS 27.0, load 7 to 17. Two workers of
  1 vCPU and 1,024 MiB, with Virtualization in Firecracker's place.
- Main at `cbace71d3`. The nine tests are the earlier ones. Four rounds in
  order: cold, unchanged, a file edited with no program changed, one program
  edited. Then all tests twice, once each.

| Median (range) of four | Seconds | CPU s here | Sent | Worker: compile | Worker: run |
|---|---:|---:|---:|---:|---:|
| Nine, worker just booted | 7.65 (5.17–9.08) | 0.61 | 8,488,391 B | 0.54 s | 0.21 s |
| Nine, unchanged | 5.12 (2.82–5.37) | 0.59 | 1,332 B | 0 | 0.22 s |
| Nine, an edit that changes no program | 6.52 (4.89–7.77) | 0.60 | 3,704 B | 0.48 s | 0.21 s |
| Nine, one program edited | 6.20 (4.79–7.19) | 0.73 | 6,496 B | 0.48 s | 0.21 s |
| 62, 53 of them compiled, one run | 42.7 | 2.45 | 11,331 B | 1.16 s | 34.4 s |
| 62, unchanged, one run | 43.4 | 2.55 | 11,331 B | 0 | 34.4 s |

A batch received 1,308 to 1,500 B for nine tests and 3,484 B for 62.
`tests.llm_talk` alone runs for 30 s. The first `--all` after a change to many
tests spends up to 10 s of CPU here to ask `lang` which of them need blobs. It
keeps the answers by code hash.

**At once.** Three clients with two revisions had two workers, and the third
waited 21 s for one that ran a 20 s test. A worker takes one batch at a time and runs
its tests one after the other.

**After cleanup.** `down` left no process and no file, and its check is part of
the test. A stopped worker takes 10 MB of disk, mostly the kernel and the image.

## After the review's fixes

The name of the toolchain now has the code hashes of the worker's own programs in
it, which `lang` has to find for every batch. The same two Macs, on `0701fe44e` with that
change, this one at a load of 80 to 135 and the M4 Pro at 5:

| | Seconds | CPU s here |
|---|---:|---:|
| Nine, worker just booted, once | 5.8 | 0.8 |
| Nine, unchanged, four times | 1.4 to 3.9 | 0.8 |
| Nine, one program edited, three times | 2.1 to 9.5 | 1.0 |
| 63, 54 of them compiled, then unchanged | 40.8 and 40.4 | 2.7 and 2.6 |

So a batch of nine costs this Mac some 0.2 s of CPU more than in the table above. Asked
apart from the tests, the same hashes took 0.6 s, four times each. A batch with `--tree`
still pays that.

## On Graviton

Another session ran an earlier state of the client and of the guest on Nitro, on
`82adc8abd`, in a trial with its own budget. That guest took 64 tests in a batch, not
96, and cut its details elsewhere. The machine was one m8g.xlarge with Firecracker 1.19.0
and three workers of 1 vCPU and 2,048 MiB. One run each:

| | Seconds | CPU s here | Worker: compile | Worker: run |
|---|---:|---:|---:|---:|
| Nine, empty worker | 4.3 | 0.64 | 0.80 s | 0.39 s |
| Three batches of nine at once, the first unchanged | 2.6, 4.8 and 4.7 | 1.80 in all | 0, 0.79 and 0.79 s | 0.39 to 0.40 s |
| 31 and 31 tests at once | 5.9 and 36.2 | 1.55 in all | 1.1 and 1.2 s | 3.1 and 33.3 s |

`tests.llm_talk` alone took 30.5 s of the 36.2 s. The 62 tests that passed on the
M5 Max passed there. A link cut after the start gave the same nine results on a second connection, and the console
showed each test started once.

## Limits

- A pass is the test's own cell. Some 16 to 26 of the 62 start others, and one of those can fail
  unseen. Their number in the result is an estimate.
- 93 of the 156 tests are excluded, [by rule or by name](../test-batch.md#which-tests-can-run).
- Memory, CPU and the disk of the worker's Mac were not limited against its other work.
