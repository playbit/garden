# 2026-12-10, cell log retention, synchronous and batched NOPs

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages. Linux 7.3.3
with 4 KiB pages, four vCPUs, 2,048 MiB and EL0 cells without nesting.

Three alternating pairs of headless boots ran `tests/hello` on disposable
stores. Each boot measured one million synchronous NOPs and one million
batched NOPs. Every boot printed its greeting and exited with code 0.

| Image | Synchronous ns/op | Batched ns/op |
|---|---|---|
| Main at `a5c6531c` | 1191, 1185, 1187 | 5, 6, 5 |
| With retained cell output | 1181, 1194, 1177 | 6, 5, 5 |

The synchronous medians were 1.187 and 1.181 µs. The batched median was
5 ns/op for both images.
