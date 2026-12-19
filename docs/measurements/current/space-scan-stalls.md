# Peer stalls during a Space scan, M4 Pro, 2–8 GiB guests

Four 2 GiB pairs with an 810 MiB holder and four forks per boot.
Worst NOP during a fork 1.89 → 1.70 ms. Worst NOP during the final
scan 0.36 → 0.56 ms and wake lateness 1.98 → 2.03 ms.

- [Dec 18, fork diagnostics](../fork-delay.md#four-forks-and-the-last-scan)

In six 8 GiB pairs with a 3,820 MiB holder, longest NOP during scans
6.22 → 0.81 ms and worst 120 Hz wake lateness 7.71 → 2.38 ms.
In six pairs covering the fourth scan (6 with CI), longest NOP during that scan
7.44 → 5.79 ms and wake lateness 8.10 → 5.96 ms.
In four fully observed 2 GiB final scans per build (4 pairs with CI), longest overlapping
NOP 1.73 → 0.38 ms and wake lateness 3.59 → 2.12 ms.

- [Dec 18, large objects](../space-recount.md#extra-pressure)
- [Dec 18, waiting threads](../space-turns.md)
- [Dec 17, Space scans](../space-scan.md)
