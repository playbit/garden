# G argument copies, bytes and ns per call

When a buffer of one integer is passed both by value to a writer and by
view, the caller makes one 16-byte copy, in the C path and in native G.
A new value passed to a writer is not copied. Such a call takes about
half the time it did with two copies. The [read-only chain](../borrowed-arguments.md#a-record-through-three-calls)
makes no payload copies.

- [Dec 27, one copy for an argument its callee writes](../one-argument-copy.md)
- [Dec 27, private arguments and filesystem calls](../private-arguments.md)
