# Memory after a Space scan, M4 Pro, 2–8 GiB guests

With the original driver, 57/57 → 106/106 admissions. Longest
peer NOP overlapping a request 6.01 → 2.19 ms. The longest
request took 109.55 → 105.17 ms.

- [Dec 18, large objects](../space-recount.md#original-driver-and-timestamped-scans)
- [Dec 18, waiting threads](../space-turns.md#same-workloads-and-sampling-windows)
- [Dec 17, bounded batches](../reclaim-batches.md)
- [Dec 17, block pool reclamation](../pool-reclaim.md)
