# Rebuilding the G source compiler

On the M5 Max, stock stage 3 reproduced the 1,510,416-byte compiler
from a frozen source closure in 1,467 ms including peer transport.
The compiler cell's RSS bound was 87,044 KiB. The edited compiler
also reproduced itself and rollback restored the original bytes.
See [the eight builds and prebuilt inputs](../native-selfhost.md).
