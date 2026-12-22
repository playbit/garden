# Rebuilding the G source compiler

On the M5 Max, stock stage 3 reproduced the 1,836,096-byte compiler
in 1,883 ms including transport. The compiler cell's RSS bound was
104,672 KiB. The edited compiler reproduced itself and rollback
restored the original bytes. Building Home Drawings from source used
at most 151,348 KiB by the same measure.
See [the compiler and application builds](../native-applications.md)
and the [earlier compiler rebuild](../native-selfhost.md).
