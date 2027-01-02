# Tests built and run by one Garden, edit to result

[Jan 1, tests with descendants](../test-groups.md). A local four-test
batch took 73.336 s of guest execution before assertions and 43.866
and 43.803 s after, mostly from shortening a mock timeout. The group
completion and outcome prototypes ran separately.

One test of nine edited, medians of eight rounds: 3.29 s when a compiler VM builds it
and an instance that stays up runs the nine, 3.06 s when one worker on this M5 Max does
both, 2.00 s when one on an M4 Pro does. Paired by round the two workers were 1.1 and
1.4 s sooner. 48 tests: 6.20, 5.33 and 4.75 s, four rounds. Every worker has 1 vCPU and
512 MiB. Load 29 to 99. The supervisor is on a branch.

With a compiler VM that stays up between builds instead, one of nine edited took 3.64 s
against 4.88 s with a VM a build and 3.74 s with the supervisor here, eight rounds at load
115 to 179. On a less busy Mac [that VM saves less](kept-compiler-vm.md).

- [Dec 30, tests built and run by one Garden](../combined-test-batch.md)
