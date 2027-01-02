# Tests built and run by one Garden, edit to result

One test of nine edited, medians of eight rounds: 3.29 s when a compiler VM builds it
and an instance that stays up runs the nine, 3.06 s when one worker on this M5 Max does
both, 2.00 s when one on an M4 Pro does. Paired by round the two workers were 1.1 and
1.4 s sooner. 48 tests: 6.20, 5.33 and 4.75 s, four rounds. Every worker has 1 vCPU and
512 MiB. Load 29 to 99.

With a compiler VM that stays up between builds instead, one of nine edited took 3.64 s
against 4.88 s with a VM a build and 3.74 s with the supervisor here, eight rounds at load
115 to 179. On a less busy Mac [that VM saves less](kept-compiler-vm.md).

As [a command](../../test-batch.md) with workers that checkouts share, nine tests took 7.7 s
on a worker just booted on an M4 Pro over ssh, 5.1 s unchanged and 6.2 s after an edit, with
0.6 to 0.7 s of CPU on this Mac. All 62 eligible tests took 43 s and 2.5 s of CPU. Four rounds, load 88 to
96 here. With an exact name for the worker's compiler nine tests take 0.8 to 1.0 s of CPU.

- [Jan 1, one command for a batch elsewhere](../test-batch-command.md)
- [Dec 30, tests built and run by one Garden](../combined-test-batch.md)
