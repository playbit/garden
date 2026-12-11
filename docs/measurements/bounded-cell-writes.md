# 2026-12-11, bounded cell writes, synchronous and batched doorbell cost

The revised supervisor bounds a cell's WRITE to one page and releases
the supervisor lock for console output. On the same machine, the median
synchronous NOP took 1,317 ns at the merge base and 1,308 ns with the
change. The median batched NOP took 6 ns on both images. The 9 ns
difference in synchronous medians is small compared with the variation
between boots.

Each invocation of `./run.sh incognito=1 _build/tests/hello.bin` timed
one million synchronous NOPs followed by one million NOPs batched 1,000
per doorbell. Each row below is a fresh base boot followed by a fresh
patched boot. All ten boots completed. The timed loops measure NOP
servicing, with console output occurring outside the timing interval.

| Pair | Base sync (ns/op) | Patched sync (ns/op) | Base batched (ns/op) | Patched batched (ns/op) |
|---|---:|---:|---:|---:|
| 1 | 1,677 | 1,722 | 12 | 8 |
| 2 | 1,668 | 1,869 | 7 | 6 |
| 3 | 1,239 | 1,222 | 6 | 6 |
| 4 | 1,317 | 1,308 | 6 | 7 |
| 5 | 1,287 | 1,253 | 6 | 6 |

The host was an Apple M5 Max (Mac17,7, 18 logical CPUs) running macOS
27.2 (26B123) with 16 KiB pages. Virtualization.framework ran one
Garden Linux 7.3.3 guest at a time with 4 KiB pages, four vCPUs,
2,048 MiB RAM, an in-memory display and EL0 cells with nesting disabled.
All boots used the same kernel image (`bb03cd07e0da`, SHA-256 prefix).
The merge base was `01458c29` (initramfs `f8e16e02acb7`) and the
revised image was built from `a8026a0a` (initramfs `363338eca149`).
