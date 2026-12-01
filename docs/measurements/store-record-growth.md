# 2026-12-01, object table growth and supervisor mappings

The store reserves virtual addresses for record metadata at open. It admits
RAM for new prefixes before using them. The record and flush tables keep
their addresses as they grow. A 257 GiB dense file takes 16,448 extent
objects plus a manifest.

The [M5 Max Garden VM](README.md#november-2026-mac-setups) ran
`tests/hello` from a 16 GiB disk in EL0 process mode, with a 4 KiB Linux
page and a 16 KiB macOS page. Each boot measured one million synchronous
NOPs and one million batched NOPs. The machine was shared with builds and
other VMs. These individual timings are sensitive to that load.

| Image | Synchronous, ns/op | Batched, ns/op |
|---|---:|---:|
| Fixed record table, `ae39440c` | 30,475 | 450 |
| Growing table and v6 compatibility fence | 49,543 | 44 |
| Growing table and bounded bulk Memory copies, three boots | 38,241 / 26,518 / 26,520 | 43 / 31 / 36 |
