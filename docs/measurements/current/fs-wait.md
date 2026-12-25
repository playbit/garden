# Waiting for a file revision, close and wake times, seven waits

A close costs the same with and without waits, 7.4 to 8.0 ms medians for
256 saves on a fresh disk. A woken reader has its answer 25 to 28 µs
after the writer. A sleeping wait does no work.

- [Dec 25, `std.fs.wait`](../fs-wait.md)
