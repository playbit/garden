# 2026-12-10, local G boot slots, tests/hello

On an Apple M5 Max (Mac17,7, macOS 27.2, 16 KiB host pages), Garden
Linux 7.3.3 ran four vCPUs with 2 GiB of RAM and 4 KiB pages. Cells
ran at EL0 with nesting disabled.

Each series used five pairs of headless boots, alternating the supervisor
from `d3d1a079` with the G4 supervisor. Both used the same kernel, cell launcher, bare
`_build/tests/hello.bin` and an incognito clone of the store. The baseline
initramfs used the same manifest with its `/init` entry pointing at the
baseline supervisor. Each boot ran one million synchronous NOPs followed
by one million batched NOPs with 1,000 per doorbell. All twenty exited zero.

| Supervisor | Synchronous ns/round trip, median (range) | Batched ns/op, median (range) |
|---|---:|---:|
| Baseline, first series | 1,414 (1,330–1,447) | 7 (7–8) |
| Initial G4 (`ad09dad7`) | 1,409 (1,339–1,433) | 7 (7–8) |
| Baseline, second series | 1,248 (1,187–1,344) | 7 (6–7) |
| G4 with trial-first source selection | 1,343 (1,213–1,354) | 7 (5–11) |

The source-slot checks run on staging, boot selection and system exit.
The paired synchronous timing ranges overlap in both series.

The staging and launcher review added a shared executable namespace check.
One headless hello boot on the same machine at `2ce3c7d6` took 1,169 ns
per synchronous round trip and 5 ns per batched op. The revised image
took 1,128 ns and 5 ns respectively. Both cells exited zero.
