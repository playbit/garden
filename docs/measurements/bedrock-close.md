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
| Chain, C | 9.583 (8.458–12.458) | 9.542 (8.417–10.333) | 9.562 (8.208–10.792) |
| Chain, shell and G | 15.500 (14.542–19.542) | 16.146 (13.958–18.875) | 17.375 (14.208–20.042) |
| Mixed, C | 7.271 (6.125–19.458) | 6.479 (5.625–9.375) | 6.688 (5.667–8.625) |
| Mixed, shell and G | 11.833 (10.292–16.333) | 11.000 (9.375–14.250) | 11.292 (8.917–13.750) |

Across 30 pairs per case the median within-pair G/C ratio was
1.72 (1.46–2.17) for the chain and 1.69 (0.60–2.42) for mixed.
The shell with G took longer in 30 and 29 pairs respectively.
Live Bedrock stays in C. No timing budget changed.

## Returning stack bounds

Linked calls and Clang 23.1.5 static frame reports bound the returning
paths. The new close decision has 508 instruction bytes and uses 32
stack bytes. The two lookup calls, drop, close and last-hold decision
all return before the [three passes](bedrock-mailbox.md#returning-stack-bounds).
The shell keeps its 144-byte frame across those passes for a conservative
144 + 528 = 672 bytes. The C caller and passes use 64 + 272 = 336 bytes.
These bounds exclude the timer, ABI probe and fatal diagnostics.
