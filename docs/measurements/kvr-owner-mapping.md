# 2026-12-02, selected KV mapping, Garden hello

The control used the runtime from PR base `dc2b964`. Its hello binary
matched the control checkout byte for byte (SHA-256 prefix `35dccd15`).
The selected-KV build included the writable-view checks and the retry
of an already-grown block (hello binary `e35e384a`).

The shared Apple M5 Max (Mac17,7) ran macOS 27.2 build 26B123 with
16 KiB pages. Each boot used Virtualization.framework, Garden Linux
7.3.3 with 4 KiB pages, four vCPUs, 2 GiB RAM, EL0 cells without
nesting, and an incognito disk. Both binaries ran on the same image.

| Boot | Runtime | Synchronous NOP, µs | Batched NOP, ns |
|---|---|---:|---:|
| 1 | Control | 42.742 | 49 |
| 2 | Selected KV | 50.517 | 41 |
| 3 | Control | 38.582 | 44 |
| 4 | Selected KV | 46.598 | 41 |

All four boots completed one million synchronous NOPs and one million
batched NOPs, 1,000 per doorbell. Hello exercises the ordinary cell and
ring path. The selected-tree fixture separately exercises KV mapping
growth and retry.
