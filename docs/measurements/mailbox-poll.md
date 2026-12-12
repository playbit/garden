# 2026-12-11, one-shot mailbox receive, hello NOP timings

The supervisor can take one message for a polling handle after serving
the endpoint's outstanding receive credits. This changes the delivery path
that the supervisor runs when it serves a cell's doorbell.

| Supervisor | Synchronous NOP, ns/op | Batched NOP, ns/op |
|---|---:|---:|
| Before one-shot receive | 1,255, 1,177 | 6, 6 |
| With one-shot receive | 1,252, 1,207 | 6, 6 |

The [M5 Max Mac](README.md#november-2026-mac-setups) ran macOS 27.2
with 16 KiB pages. Garden ran Linux 7.3.3 with 4 KiB pages, 2,048 MiB,
four vCPUs, nesting disabled and an incognito store. Both images used
the gateway branch merged with main at `8bb9de29`, the same runner,
kernel and hello binary. Only the supervisor's mailbox implementation
differed. The four boots ran in the order before, after, after, before.
Each ran one million synchronous NOPs and one million batched NOPs.
