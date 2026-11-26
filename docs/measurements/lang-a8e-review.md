# 2026-11-26, A8e review, private image admission and snapshot startup

Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages. Virtualization.framework
ran Linux 7.3.3 with 4 KiB pages, four vCPUs, 2,048 MiB and nesting disabled.
Each boot used a disposable clone of the same store.

## Named spawn

The revised supervisor checks namespace requirements on the child's private
binary copy. Both entries of `tests.spawnbench` use the same binary and
spawn name. One reads its own integer and the other also reads the parent's
committed integer. Each boot discards a warm-up pair. Entries then alternate
for 20 pairs timed through STARTED. Each cell returns the expected value.

| µs per start | Boot 1 | Boot 2 | Boot 3 | Boot 4 | Boot 5 | Median |
|---|---:|---:|---:|---:|---:|---:|
| Ordinary | 513 | 501 | 520 | 508 | 495 | 508 |
| Bound | 767 | 750 | 792 | 802 | 754 | 767 |
| Paired difference | 254 | 249 | 272 | 294 | 259 | 259 |

Binding the fixed-size root added 259 µs at the median. The per-boot
range was 249–294 µs. The [original A8e measurement](lang-a8e.md)
describes the same benchmark before review.

## Guest hello

Three boots of the original PR head `f900fa12` alternated with three of the
review fixes at `fc70d7bc`. Each used its matching supervisor and hello binary
and measured one million operations.

| | Original, in boot order | Revised, in boot order |
|---|---|---|
| Synchronous round trip, ns | 25,419 / 32,470 / 37,262 | 22,565 / 24,938 / 23,546 |
| Batched operation, ns | 27 / 48 / 46 | 27 / 27 / 27 |

Median synchronous time was 32.470 µs before and 23.546 µs after.
Median batched time was 46 ns before and 27 ns after.
