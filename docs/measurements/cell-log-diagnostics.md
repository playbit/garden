# 2026-12-10, cell log diagnostics

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages. Linux 7.3.3
with 4 KiB pages, four vCPUs, 2,048 MiB and EL0 cells without nesting.
Three alternating pairs of headless boots ran `tests/hello` on disposable
stores. Every boot printed the greeting and exited with code 0.

| Image | Synchronous NOP, ns/op | Batched NOP, ns/op |
|---|---|---|
| Main at `722381e0` | 1111, 1110, 1140 | 5, 5, 5 |
| With separate diagnostic rows and final stdout on task failure | 1102, 1140, 1149 | 5, 5, 5 |

The synchronous medians were 1.111 and 1.140 µs. The batched median
was 5 ns/op on both images.
