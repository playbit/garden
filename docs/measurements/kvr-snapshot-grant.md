# 2026-12-02, selected Space snapshot grants, guest hello and mapping

Apple M5 Max (Mac17,7), macOS 27.2 build 26B123, 16 KiB host pages.
Garden Linux 7.3.3 used 4 KiB pages, four vCPUs and 2 GiB RAM under
Virtualization.framework. Each headless boot used an incognito store and
EL0 process cells with nesting disabled.

The control image was built from `626a46f`. The changed supervisor
allows an owner to substitute SNAPSHOT for Space READ on clone and move
the resulting snapshot-only grant. Both images ran the same hello binary.
Each boot timed one million synchronous NOPs and one million batched
NOPs, 1,000 per doorbell. Both clocks agreed to the printed millisecond.

| Boot | Supervisor | Synchronous NOP, µs | Batched NOP, ns |
|---|---|---:|---:|
| 1 | Control | 33.844 | 30 |
| 2 | Snapshot grant | 24.933 | 31 |
| 3 | Control | 25.875 | 29 |
| 4 | Snapshot grant | 25.244 | 30 |

One additional boot of `tests/bench` per image timed the existing live
map operations. The owner fixture separately checks committed-only maps
during an open writer. The shared host was also building Garden during
the control measurements. These runs establish no performance budget.

| SPACE_MAP, µs | Control | Snapshot grant |
|---|---:|---:|
| 32 blocks before first write | 512 | 128 |
| 32 blocks with committed revisions | 176 | 23 |
| 256 blocks with committed revisions | 36 | 22 |
