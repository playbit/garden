# 2026-12-14, Cell completion, hello

Compare `6bc58d26` (A) with Cell completion (B) on the
[usual M5 Max Garden VM](README.md#the-usual-machine), macOS 27.2,
16 KiB Mac pages, Linux 7.3.3, 4 KiB Linux pages, EL0 without nesting.
Four vCPUs, 2,048 MiB and a fresh disk clone per boot. Use the same
`tests/hello.bin` and runner with each image. Each boot measures one
million synchronous NOPs, then one million in batches of 1,000.

| Build | Sync ns per round trip | Batched ns per op |
|---|---|---|
| A | 1,437 | 7 |
| B | 1,355 | 7 |
| B | 1,245 | 6 |
| A | 1,218 | 6 |
| B | 1,184 | 6 |
| A | 1,195 | 6 |
| A | 1,604 | 22 |
| B | 1,257 | 6 |

Medians for the four balanced pairs were 1,327.5 and 6.5 ns before,
1,251 and 6 ns after. All boots completed. Three earlier baseline boots
gave 1,600–1,620 and 8 ns. The ranges overlap on the shared Mac.
Hello exercises the common ring path and does not wait on a child.
