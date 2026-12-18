# Memory after a Space scan, M4 Pro, 2–8 GiB guests

The six 8 GiB pressure pairs without CI admitted 18/18 → 18/18
requests. Longest NOP overlapping a request fell from 7.85 to 2.39 ms.

With the original driver (8/10 pairs with CI), 53/53 → 94/94 admissions. Longest
peer NOP overlapping a request 60.65 → 148.05 ms. Both occurred during
forks with CI active. The longest
request took 116.42 → 148.37 ms.

- [Dec 18, large objects](../space-recount.md#original-driver-and-timestamped-scans)
- [Dec 18, waiting threads](../space-turns.md#same-workloads-and-sampling-windows)
- [Dec 17, bounded batches](../reclaim-batches.md)
- [Dec 17, block pool reclamation](../pool-reclaim.md)
