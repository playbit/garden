# 2026-11-30, G resource launch with starter-supplied spaces, tests/hello

[EL0 on the M5 Max](README.md#november-2026-mac-setups).
Three alternating pairs compared main at `6b8de0b1` with the merged
supervisor. Both used the same kernel, launcher, Hello binary and incognito
store template. A private agent socket kept the watchdog from interrupting
the timing loops. No other guest for this task ran during the measurements.

Supervisor SHA-256 on main was `1f105627657d21813bfcd58cf47297222e63152b164a842e35f282169aa24646`. On the merge it was `c418f49d91f8dd77cc293826d7c549cfa418eb6de2e664a0817790a8f60fdb35`.
The initramfs lists differed only in the supervisor. Each guest completed
one million synchronous NOPs and one million NOPs batched 1,000 per
doorbell and exited 0.

| Pair | Main synchronous (µs) | Merge synchronous (µs) | Main batched (ns/op) | Merge batched (ns/op) |
|---|---:|---:|---:|---:|
| 1 | 25.067 | 27.449 | 32 | 32 |
| 2 | 24.285 | 32.028 | 29 | 31 |
| 3 | 31.166 | 27.988 | 31 | 29 |
| Median | 25.067 | 27.988 | 31 | 31 |

Hello exercises the ring and the existing mapping path. It has no resource
slots. The [B1 baseline](sv-b1-start-grants.md) includes separate timings
for starts that supply the heap and store. The [earlier resource series](g-resource-launch.md)
predates those grants. The host was shared and this series does not establish
a performance change.
