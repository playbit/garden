# Peer stalls during a Space scan, M4 Pro, 2–8 GiB guests

In six 8 GiB pairs with a 3,820 MiB holder, longest NOP during scans
6.02 → 0.80 ms and worst 120 Hz wake lateness 6.75 → 2.30 ms.
In six pairs covering the fourth scan, longest NOP during that scan
6.59 → 0.52 ms and wake lateness 7.49 → 2.29 ms.
In four fully observed 2 GiB final scans per build, longest overlapping
NOP 1.73 → 0.36 ms and wake lateness 3.59 → 2.18 ms.

- [Dec 18, large objects](../space-recount.md#extra-pressure)
- [Dec 18, waiting threads](../space-turns.md)
- [Dec 17, Space scans](../space-scan.md)
