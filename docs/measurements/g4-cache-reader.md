# 2026-12-14, G4 first cell, cached executable read

The G first cell took a median **1.084 ms** (0.845–9.165 ms) to read and
check the 71,476-byte headless root on the 19b8ffe6 base. The inline test
program occupied 80,116 bytes of the 1 MiB init region (7.6%).

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages.
Virtualization.framework with four vCPUs, 2 GiB RAM and no nesting.
Linux 7.3.3, 4 KiB guest pages, EL0 cells.

At 4b (48d97f3d), run `python3 tests/bootstrap.py` after `gmake`. The test stages the
headless system on a disposable 512 MiB disk, installs the G reader in
the inline trial region and starts five fresh VMs on the same disk
with the network and build port off. Host file caches may be warm.
The two runs used the same reader on different revisions of the typed
initial grants branch. Host load varied. The earlier run on b4f72d81
had a median of 1.832 ms (1.375–3.951 ms).

| Boot | b4f72d81, ns | 19b8ffe6, ns |
|---|---:|---:|
| 1 | 3,951,458 | 1,084,042 |
| 2 | 2,521,458 | 1,034,917 |
| 3 | 1,374,792 | 844,875 |
| 4 | 1,831,625 | 1,266,125 |
| 5 | 1,457,416 | 9,165,458 |

The interval starts after reading the selected slot prefix. It includes
loading the expected startup type, the committed KV lookup, reading the
private Space, hashing and copying into Memory, dropping the writer and
checking the trailer. It excludes VM startup and slot selection. The
first cell exits before publishing or starting a program.
