# `tests/hello`, one synchronous NOP / batched NOP

M4 Pro, six alternating pairs. Synchronous 1,169 → 1,162.5 ns and batched
6 → 6 ns per operation, medians. CI was present in 5/6 pairs.

- [Dec 18, waiting threads](../space-turns.md#doorbell-control)
- [Dec 18, large objects](../space-recount.md#doorbell-control)
- [Dec 17, boot publication removal](../boot-publication-removal.md)
