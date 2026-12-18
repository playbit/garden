# G pixel tile

4.093 ns/pixel with byte offsets, 0.313 through a shared u32 view and 0.101 in
a private array. Seven boots on M5 Max. Only the byte store has a release
barrier.

- [Dec 12, typed Memory](../typed-memory.md)
