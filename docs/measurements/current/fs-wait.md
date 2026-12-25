# Waiting for a file revision, close and wake times, seven waits

On an unencrypted mount with nobody waiting, a close costs what it did
before, medians of 7.4 to 8.0 ms for 256 saves on a fresh disk. Seven
sleeping waits add nothing visible in blocks of 64 saves. A woken
reader has its answer 25 to 28 µs after the writer. A sleeping wait does
no work.

- [Dec 25, `std.fs.wait`](../fs-wait.md)
