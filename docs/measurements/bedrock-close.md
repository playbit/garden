# 2026-12-29, capability drop through pair teardown, µs per 120 queues

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB host pages.
Virtualization.framework, nesting off, Linux 7.3.3, 4 KiB guest pages,
one vCPU, 512 MiB. [Track C](../bedrock_plan.md#capability-drop-through-pair-teardown)
on ae23c3ed5 with this change. [Run it](../running.md#bedrock-conformance-and-proofs).

One slot holds the first receiver. Each queue has one message and
the first 119 messages each carry RECV on the next queue. The first
message is pending and carries a charged Space snapshot. The first
two messages each carry a pooled blob table with SEND on 60 peers.

- **Chain** drops the last RECV on endpoint 2. All 120 queues drain,
  both tables go and teardown frees 120 pairs.
- **Mixed** drops SEND and RECV on 2, offering peer 3 before closing
  queue 2. A dormant receiver on 122 stops the cascade after 60 queues.
  Both tables go. An outside SEND on 5 keeps the discarded pair 4 and
  5. Teardown frees 59 pairs and keeps 61.

Three boots of one executable. Each entry gives the median and range
of ten samples at 24 ticks per µs, including scheduling delays. C went
first in odd pairs and the shell with G in even pairs. One indirect
call covers the request checks and lookup through the final store
notification request, including clearing two 64 KiB units. Setup,
state comparison and callback delivery are outside the timer.

| Case and path | First boot | Second boot | Third boot |
|---|---:|---:|---:|
| Chain, C | 8.688 (7.958–9.250) | 9.208 (8.417–234.917) | 9.500 (8.500–10.625) |
| Chain, shell and G | 13.667 (12.833–15.458) | 15.583 (14.083–38.792) | 15.354 (14.083–19.167) |
| Mixed, C | 7.542 (6.708–9.042) | 7.521 (6.958–134.167) | 7.188 (6.417–8.208) |
| Mixed, shell and G | 12.250 (10.500–14.417) | 12.188 (10.542–19.292) | 11.979 (11.417–37.542) |

Across 30 pairs per case the median within-pair G/C ratio was
1.62 (0.07–4.31) for the chain and 1.64 (0.14–5.85) for mixed.
The shell with G took longer in 29 pairs in each case. Both long
C samples in the second boot are included. Live Bedrock stays in C.
No timing budget changed.

## Returning stack bounds

Linked calls and Clang 23.1.5 static frame reports bound the returning
paths. The new close decision has 508 instruction bytes and uses 32
stack bytes. The two lookup calls, drop, close and last-hold decision
all return before the [three passes](bedrock-mailbox.md#returning-stack-bounds).
The shell keeps its 144-byte frame across those passes for a conservative
144 + 528 = 672 bytes. The C caller and passes use 64 + 272 = 336 bytes.
These bounds exclude the timer, ABI probe and fatal diagnostics.
