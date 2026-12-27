# 2026-12-27, mailbox reachability through discard, µs per 512-endpoint cycle

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB host pages.
Virtualization.framework, nesting off, Linux 7.3.3, 4 KiB guest pages,
one vCPU, 512 MiB. [Track C](../bedrock_plan.md#from-reachability-to-discard)
on 1d538511e with this change. [Run it](../running.md#bedrock-conformance-and-proofs).

Each queue holds one message granting RECV on the next endpoint.
Without a root, the walk reports all 512 endpoints. The handoff marks
and lists them, records three close requests per endpoint, drains all
queues and checks that no receiver remains. With one dormant receiver
the walk reaches the entire cycle and the discard stack stays empty.

Three boots of the same isolated executable. Each entry gives the median
and range of ten samples, including scheduling delays. C went first in
odd pairs and the shell with G first in even pairs.

| Case and path | First boot | Second boot | Third boot |
|---|---:|---:|---:|
| Drain, C | 13.208 (12.333–14.042) | 12.396 (11.542–12.833) | 12.062 (11.042–12.292) |
| Drain, shell and G | 43.229 (41.542–55.792) | 40.812 (40.167–45.750) | 40.854 (40.083–42.042) |
| Keep, C | 12.208 (7.792–12.917) | 11.146 (10.125–12.542) | 11.083 (8.875–12.833) |
| Keep, shell and G | 25.333 (23.667–34.083) | 24.479 (23.125–34.542) | 24.062 (22.125–34.333) |

Divide ticks by 24 to get microseconds. Each sample times one indirect
call through the final check, including the walk over 1,026 object rows.
The shell makes 5,643 G calls to drain the cycle and 3,595 to keep it.
Setup and byte comparison are outside the timer. Neither path runs
service callbacks, wakes cells, unbinds objects or frees endpoint pairs.

Across 30 pairs per case, median within-pair G/C time ratios were 3.40
(3.06–4.06) for drain and 2.18 (1.85–3.86) for keep. The shell with G
took longer in all 60 pairs. Live Bedrock stays in C. No budget changed.

Linked calls and Clang 23.1.5 frame reports bound returning paths.
The walk returns before the handoff starts. At the deepest point C
uses 32 bytes plus the [176-byte drain](bedrock-discard.md), or 208.
The shell uses 16 plus 160 for the handoff plus 224 for the drain,
or 400. The new G leaf uses 16 stack bytes and 940 instruction bytes.
It returns before the shell calls the drain. The bounds exclude the
timer, ABI probe and fatal diagnostics.
