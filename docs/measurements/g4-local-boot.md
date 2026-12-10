# 2026-12-10, local G boot slots, tests/hello

On an Apple M5 Max (Mac17,7, macOS 27.2, 16 KiB host pages), Garden
Linux 7.3.3 ran four vCPUs with 2 GiB of RAM and 4 KiB pages. Cells
ran at EL0 with nesting disabled.

Five pairs of headless boots alternated the supervisor from `d3d1a079`
and the G4 supervisor. Both used the same kernel, cell launcher, bare
`_build/tests/hello.bin` and an incognito clone of the store. The baseline
initramfs used the same manifest with its `/init` entry pointing at the
baseline supervisor. Each boot ran one million synchronous NOPs followed
by one million batched NOPs with 1,000 per doorbell. All ten exited zero.

| Supervisor | Synchronous ns/round trip, median (range) | Batched ns/op, median (range) |
|---|---:|---:|
| Before G4 | 1,414 (1,330–1,447) | 7 (7–8) |
| With G4 | 1,409 (1,339–1,433) | 7 (7–8) |

The source-slot checks run on staging, boot selection and system exit.
The two synchronous timing ranges overlap.
