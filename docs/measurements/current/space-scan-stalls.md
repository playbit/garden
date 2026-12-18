# Peer stalls during a Space scan, M4 Pro, 2–8 GiB guests

In six 8 GiB pairs with a 3,820 MiB holder, longest NOP during scans
29.51 → 6.22 ms and worst 120 Hz wake lateness 58.95 → 7.59 ms.
In six more pairs with full coverage of the fourth scan, longest NOP
during that scan 24.29 → 6.63 ms and wake lateness 18.24 → 7.69 ms.
In four fully observed 2 GiB final scans per build, longest overlapping
NOP 4.82 → 1.61 ms and wake lateness 8.45 → 3.39 ms.

- [Dec 18, waiting threads](../space-turns.md)
- [Dec 17, Space scans](../space-scan.md)
