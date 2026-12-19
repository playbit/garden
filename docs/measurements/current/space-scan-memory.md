# Memory after a Space scan, M4 Pro, 2–8 GiB guests

Eight 2 GiB pairs with CI running and an 810 MiB holder.
129/129 → 121/121 forks admitted. Worst overlapping NOP
21.75 → 5.02 ms. Worst wake lateness during forks 22.09 → 3.88 ms,
over the full window 22.09 → 44.41 ms.

- [Dec 18, CI during forks](../fork-delay.md#with-ordinary-output)

Four 2 GiB pairs with an 810 MiB holder and a blocked console.
64/64 → 56/56 forks admitted, 158.40 → 14.30 ms longest call.
The maximum for the first fork exposed to the blocked pipe fell
from 158.40 to 2.30 ms.

- [Dec 18, fork diagnostics](../fork-delay.md#full-output-pipe)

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
