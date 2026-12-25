# Waiting for a file revision and the session limit

Ten sessions fit in the file service. They take 57 of its 64 data stacks
and at most 67 of its 68 channel records. A larger limit needs more
channel records in every cell.

Neither a sleeping wait nor the larger limit adds anything visible to a
close on an unencrypted mount. A woken reader has its answer 23 to 40 µs
after the writer. A sleeping wait does no work. A merge in the resolver
takes 25 µs where it took 45 µs.

- [Dec 25, ten sessions](../fs-sessions.md)
- [Dec 25, `std.fs.wait`](../fs-wait.md)
