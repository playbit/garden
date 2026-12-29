# 2026-12-28, reachability through pair teardown, µs per 120 queues

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB host pages.
Virtualization.framework, nesting off, Linux 7.3.3, 4 KiB guest pages,
one vCPU, 512 MiB. [Track C](../bedrock_plan.md#reachability-through-pair-teardown)
on a26529f2e with this change. [Run it](../running.md#bedrock-conformance-and-proofs).

The walk scans 244 rows. Each queue holds one message. The first
message is pending and carries a charged Space grant. As in the
[three discard passes](bedrock-mailbox.md), the first two messages
carry pooled blob tables binding SEND on all 120 peers.

- **Cycle**. The last queue holds RECV on the first. No root reaches
  any queue. The sweep lists 120, discard drains all and teardown
  frees every pair. The final check sees 120 free rows.
- **Mixed**. Queue 2 is already listed. A dormant receiver on 122
  protects the last 60 messages in the chain. The sweep lists 59 more
  queues. Both tables go, but an outside SEND on 5 keeps the pair
  with 4. The final check sees 58 free rows and one empty Channel.
  In all, 59 pairs go and 61 stay.

Three boots of one executable. Each entry is the median and range
of ten samples, including scheduling delays, at 24 ticks per µs. C
went first in odd pairs, the shell with G in even pairs. One indirect
call covers the walk through the final check, including recording
requests and clearing two 64 KiB units. Setup, byte comparison and
delivery of callbacks are outside the timer.

| Case and path | First boot | Second boot | Third boot |
|---|---:|---:|---:|
| Cycle, C | 9.958 (9.000–12.042) | 10.500 (9.250–10.833) | 10.229 (9.083–12.583) |
| Cycle, shell and G | 21.854 (20.417–29.583) | 21.625 (19.542–25.958) | 23.125 (20.750–29.917) |
| Mixed, C | 8.333 (6.875–10.000) | 8.771 (7.417–9.417) | 8.625 (8.000–9.750) |
| Mixed, shell and G | 17.375 (16.125–24.500) | 18.833 (17.542–22.333) | 18.812 (16.833–25.083) |

Across 30 sample pairs per case the median within-pair G/C ratio
was 2.19 (1.70–2.79) for the cycle and 2.15 (1.75–3.30) for mixed.
The shell with G took longer in every pair. Live Bedrock stays in C.
No timing budget changed.

## Returning stack bounds

Linked calls and Clang 23.1.5 static frame reports bound the returning
paths. The walk returns before the handoff. The handoff leaf uses
1,104 instruction bytes and 16 stack bytes. It returns before any
pass starts. The shell keeps the 16-byte driver and 160-byte handoff
frames across the [three passes](bedrock-mailbox.md#returning-stack-bounds),
giving a conservative 16 + 160 + 528 = 704 bytes. The C driver and
passes use 32 + 272 = 304 bytes. These exclude the timer, ABI probe
and fatal diagnostics.

## Queue-only handoff

The [512-endpoint cycle](bedrock-handoff.md) uses the same revised
handoff. Across the same boots, the median within-pair G/C time
ratios were 3.42 (2.29–4.89) to drain and 2.30 (1.74–3.99) to keep.
G took longer in all 30 pairs in each case. The [returning bounds](bedrock-mailbox.md#earlier-cases-in-the-same-executable)
remain 400 bytes for the shell with G and 224 for C.
