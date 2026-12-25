# Waiting for a file revision and the session limit

Ten sessions fit in the file service. They take 57 of its 64 data stacks
and at most 76 of its 80 channel records. Each further session takes one
of the first and three of the second.

Neither a sleeping wait nor the larger limit adds anything visible to a
close on an unencrypted mount. A woken reader has its answer 23 to 40 µs
after the writer. A sleeping wait does no work. A merge in the resolver
takes 25 µs where it took 45 µs.

- [Dec 25, ten sessions](../fs-sessions.md)
- [Dec 25, `std.fs.wait`](../fs-wait.md)
