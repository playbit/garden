# 2026-11-26, A8e, the startup cost of binding a committed root

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB Mac pages. Virtualization.framework
ran Garden's Linux 7.3.3 with 4 KiB pages, four vCPUs, 2,048 MiB and nesting
disabled. Each benchmark boot used a disposable clone of the same store.

## Named spawn through STARTED

`tests.spawnbench` alternates two entries of the same binary under the same
name. Both open the child's table. The ordinary entry reads its own committed
integer. The bound entry also reads the parent's committed integer from a
one-block table. Both return 1. The parent times from just before spawn
through STARTED, receives the result and waits for the channel to close
before the next spawn. The benchmark discards one warm-up pair and reports
the mean of the next 20 pairs per boot.

| Mean per start, µs | Boot 1 | Boot 2 | Boot 3 | Boot 4 | Boot 5 | Median of boot means |
|---|---:|---:|---:|---:|---:|---:|
| Ordinary named spawn | 482 | 506 | 491 | 479 | 503 | 491 |
| Bound named spawn | 736 | 758 | 737 | 726 | 782 | 737 |
| Additional time in that boot | 254 | 252 | 246 | 247 | 279 | 252 |

Reading the bound integer added 252 µs at the median of the five paired
differences. Variable-size roots also require a committed object copy.
The timing above covers a fixed-size root.

## Ring

Three boots of main at `050cdf11` alternated with three A8e boots in the
same sitting. Both supervisors and both hello binaries were built from
their respective sources. Each `tests/hello` run measured one million
operations.

| | Main, in boot order | A8e, in boot order |
|---|---|---|
| Synchronous round trip, ns | 22,584 / 24,181 / 23,702 | 24,519 / 23,901 / 22,937 |
| Batched operation, ns | 27 / 28 / 27 | 28 / 28 / 29 |

The median synchronous round trip was 23.702 µs before and 23.901 µs after.
The median batched operation was 27 ns before and 28 ns after.
