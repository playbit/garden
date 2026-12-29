# Rebuilding the G source compiler

The minimal VM rebuilt the native batch program (2,151,076 bytes)
and the installed compiler entry (2,125,188 bytes) on the M5 Max.
Both stabilized on the second build after an instruction change.
Restoring the sources reproduced both original binaries.
[Dec 28, replacing the compiler](../compiler-replacement.md)

## Earlier test driver

On the M5 Max, stock stage three rebuilt the 2,030,432-byte Mac
compiler in a median of 2,126.96 ms across ten pairs. The seed took
921.49 ms. The median stage three peak was 100,596 KiB for the compiler
and the median upper bound for guest user space was 127,604 KiB.
The edited compiler stabilized at 2,030,480 bytes. Restoring the
original source reproduced the stock binary.

Compiling Home Drawings peaked at 121,884 KiB for the Mac profile
and 121,888 KiB for the web profile.

- [Dec 22, paired source rebuilds and rollback](../native-rebuild.md)
- [Dec 22, both target profiles](../native-corpus.md)
- [Earlier compiler and application builds](../native-applications.md)
- [Earlier rebuild](../native-selfhost.md)
