# 2026-12-14, G4 first cell, cached executable read

The G first cell took a median **1.832 ms** (1.375–3.951 ms) to read and
check the 71,476-byte headless root. The inline test program occupied
80,116 bytes of the 1 MiB init region (7.6%).

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages.
Virtualization.framework with four vCPUs, 2 GiB RAM and no nesting.
Linux 7.3.3, 4 KiB guest pages, EL0 cells.

Run `python3 tests/bootstrap.py` after `gmake`. The test stages the
headless system on a disposable 512 MiB disk, installs the G reader in
the inline trial region and starts five fresh VMs on the same disk
with the network and build port off. Host file caches may be warm.

| Boot | Elapsed ns |
|---|---:|
| 1 | 3,951,458 |
| 2 | 2,521,458 |
| 3 | 1,374,792 |
| 4 | 1,831,625 |
| 5 | 1,457,416 |

The interval starts after reading the selected slot prefix. It includes
loading the expected startup type, the committed KV lookup, reading the
private Space, hashing and copying into Memory, dropping the writer and
checking the trailer. It excludes VM startup and slot selection. The
first cell exits before publishing or starting a program.
