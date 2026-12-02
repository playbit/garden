# 2026-12-02, A3 mailbox extraction, tests/hello

Eight paired boots compared `origin/main` at `dc2b964` with the extracted
supervisor at `5558c6b`. Each boot ran the same C `tests/hello` binary as
one EL0 cell on a disposable clone of the store. It timed one million
synchronous NOPs and one million batched NOPs, 1,000 per doorbell, and
cross-checked the elapsed time with the supervisor clock.

The shared Apple M5 Max (Mac17,7, 18 logical CPUs) ran macOS 27.2 with
16 KiB pages. Virtualization.framework ran Garden Linux 7.3.3 with 4 KiB
pages, four vCPUs, 2,048 MiB RAM and nesting disabled.
[Measurement procedure](README.md#adding-an-entry)

| Supervisor | Synchronous NOP, µs (min / median / max) | Batched NOP, ns (min / median / max) |
|---|---:|---:|
| Main | 27.553 / 36.639 / 55.763 | 29 / 35 / 44 |
| A3 | 24.832 / 35.894 / 54.168 | 29 / 44 / 56 |

| Pair | First boot | Main, µs / ns | A3, µs / ns |
|---:|---|---:|---:|
| 1 | Main | 27.553 / 32 | 26.184 / 29 |
| 2 | Main | 27.586 / 29 | 35.906 / 54 |
| 3 | Main | 37.242 / 29 | 35.881 / 47 |
| 4 | Main | 29.641 / 32 | 24.832 / 29 |
| 5 | Main | 46.058 / 38 | 54.168 / 50 |
| 6 | A3 | 38.258 / 40 | 25.069 / 31 |
| 7 | A3 | 36.036 / 42 | 36.192 / 41 |
| 8 | A3 | 55.763 / 44 | 50.234 / 56 |

All 16 paired boots completed. An initial baseline boot before editing
measured 30.286 µs / 38 ns and is outside the paired series.
Local build work overlapped part of the first five pairs. The last three
pairs ran after this worktree's build and guest fixtures finished. The
paired differences changed sign on the shared host. This series leaves
the cost of the extraction unresolved within that variation.
