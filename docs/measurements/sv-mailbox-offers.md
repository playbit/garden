# 2026-12-02, mailbox offers per message, tests/hello

Two pairs of boots compared the supervisor at `0fc2e00` with the
per-message offer at `deb6456`. Each pair ran the earlier image first.
Both images booted the same kernel and C `tests/hello` binary with one
EL0 cell on a disposable store clone. Each boot timed one million
synchronous NOPs and one million batched NOPs, 1,000 per doorbell, using
the cell counter and supervisor clock.

The shared Apple M5 Max (Mac17,7, 18 logical CPUs) ran macOS 27.2 with
16 KiB pages. Virtualization.framework ran Garden Linux 7.3.3 with 4 KiB
pages, four vCPUs, 2,048 MiB RAM and nesting disabled. The paired boots
used an idle private agent socket and disabled the build port on both
images so hello could finish beyond the runner’s 120-second watchdog.
[Measurement procedure](README.md#adding-an-entry)

| Pair | Before, synchronous µs / batched ns | After, synchronous µs / batched ns |
|---:|---:|---:|
| 1 | 458.805 / 546 | 291.747 / 1618 |
| 2 | 413.743 / 192 | 333.000 / 65 |

| Supervisor | Synchronous µs (min / median / max) | Batched ns (min / median / max) |
|---|---:|---:|
| Before | 413.743 / 436.274 / 458.805 | 192 / 369 / 546 |
| After | 291.747 / 312.374 / 333.000 | 65 / 841.5 / 1618 |

An initial baseline boot and three subsequent baseline attempts reached
the greeting and timed out at 120 seconds. The host was under heavy
load, and guest fixture runs overlapped part of the paired series. Hello
measures the common doorbell path. Mailbox fan-out latency requires a
message workload. The shared-host variation limits this comparison.
