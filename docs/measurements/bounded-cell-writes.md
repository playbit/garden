# 2026-12-11, bounded cell writes, synchronous and batched doorbell cost

The integrated supervisor took a median of 1,562 ns per synchronous NOP
versus 1,506 ns on main. Batched NOPs took a median of 8 ns on both.
The 56 ns increase in the synchronous median was smaller than the spread
across five boots of either build.

Each invocation of `./run.sh incognito=1 _build/tests/hello.bin` timed
one million synchronous NOPs followed by one million NOPs batched 1,000
per doorbell. The timed loops measure NOP servicing, with console output
outside the timing interval. Each pair was a fresh base boot followed by
a fresh patched boot. All twenty boots in the two series completed.

The host was an Apple M5 Max (Mac17,7, 18 logical CPUs) running macOS
27.2 (26B123) with 16 KiB pages. Virtualization.framework ran one
Garden Linux 7.3.3 guest at a time with 4 KiB pages, four vCPUs,
2,048 MiB RAM, an in-memory display and EL0 cells with nesting disabled.
All boots used the same kernel image (`bb03cd07e0da`, SHA-256 prefix).

## Integrated comparison

The base was main at `3f70a315` (initramfs `804223a697d8`). The revised
image was `c9b2dae6` (initramfs `f99857eed5eb`). Both builds used the
same Mac runner (`2e1179f80d0b`). Synchronous NOPs ranged from
1,470 to 2,028 ns on main and 1,487 to 2,327 ns with the change.
Batched NOPs ranged from 7 to 16 ns on main and 7 to 8 ns with the change.

| Pair | Base sync (ns/op) | Patched sync (ns/op) | Base batched (ns/op) | Patched batched (ns/op) |
|---|---:|---:|---:|---:|
| 1 | 1,621 | 1,504 | 8 | 8 |
| 2 | 1,499 | 1,487 | 7 | 8 |
| 3 | 1,470 | 1,905 | 8 | 7 |
| 4 | 2,028 | 2,327 | 16 | 7 |
| 5 | 1,506 | 1,562 | 7 | 8 |

## Before integration

Against the earlier merge base `01458c29` (initramfs `f8e16e02acb7`),
the then-current revision `a8026a0a` (initramfs `363338eca149`) took
1,308 ns per synchronous NOP versus 1,317 ns at the base. The batched
median was 6 ns on both.

| Pair | Base sync (ns/op) | Patched sync (ns/op) | Base batched (ns/op) | Patched batched (ns/op) |
|---|---:|---:|---:|---:|
| 1 | 1,677 | 1,722 | 12 | 8 |
| 2 | 1,668 | 1,869 | 7 | 6 |
| 3 | 1,239 | 1,222 | 6 | 6 |
| 4 | 1,317 | 1,308 | 6 | 7 |
| 5 | 1,287 | 1,253 | 6 | 6 |
