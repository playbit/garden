# 2026-11-26, store step 3c, retirement and recovery

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages. Virtualization.framework
ran Linux 7.3.3 with 4 KiB pages, four vCPUs, 2,048 MiB, nesting disabled.
Guest hello measured one million operations per mode on each image.

| ns per operation | Before | After |
|---|---:|---:|
| Synchronous | 23,439 | 25,408 |
| Batched | 27 | 28 |

After adding the wake for a last close behind held records, guest hello
measured 25,524 ns synchronous and 28 ns batched. The preceding build on
the same guest measured 24,903 ns and 28 ns. The snapshot-flush follow-up
measured 23,789 ns and 27 ns against 33,111 ns and 33 ns before the change.

Three boots of `tests/reclaim` and `tests/stall` shared one disposable
4 GiB disk. Each reclaim cell wrote one object and retired it. The supervisor
timed productive walk steps under its lock and timed the unlink through the
flush returning its pages. The stall cell's synchronous-committer probe
spanned both the writes and the walk.

| Object | Unlink through free-page flush | Walk mean / longest | Stall round trip mean / longest |
|---|---:|---:|---:|
| One 4 KiB page | 15.254 ms | 2.875 / 10.250 µs | 34.263 µs / 259 µs |
| 1 GiB, whole blocks | 16.332 ms | 50.590 / 78.500 µs | 45.824 µs / 11.330 ms |
| 1 GiB, blocks written in halves | 36.300 ms | 83.609 / 110.083 µs | 60.700 µs / 10.377 ms |

A runner killed after the page-written object's synchronous unlink left
one listed record and 784,793 free pages. The host verified the stopped
disk. Recovery took 74 steps and 20.119 ms. After booting a counter,
the verifier found zero listed records and 1,048,414 free pages.

A separate 2 GiB disk held 1,000 empty objects explicitly unlinked and
flushed without a walk. The host verified all 1,000 were listed. At
guest open, 2,000 steps retired all records in 423 µs.
