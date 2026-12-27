# G argument copies in the C path, bytes per call

When a buffer of one integer is passed both by value to a writer and
by view, the compiler copies 32 bytes. Either single 16-byte snapshot
worked in the isolated experiment. Keep the [read-only chain](../borrowed-arguments.md#a-record-through-three-calls)
free of payload copies.

- [Dec 27, private arguments and filesystem calls](../private-arguments.md)
