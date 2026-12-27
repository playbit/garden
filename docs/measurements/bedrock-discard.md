# 2026-12-27, bounded mailbox discard, ns per message

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB host pages.
Virtualization.framework, nesting off, Linux 7.3.3, 4 KiB guest pages,
one vCPU, 512 MiB. [Track C](../bedrock_plan.md#bounded-mailbox-discard)
on eaa1d21e4 with this change. [Run it](../running.md#bedrock-conformance-and-proofs).

Three boots of one ARM64 executable. Each cell gives the median and
range for ten samples, including scheduling delays. C ran first in odd
pairs and the shell with G first in even pairs.

| Case and path | First boot | Second boot | Third boot |
|---|---:|---:|---:|
| Buffered, C | 2.899 (2.726–4.461) | 3.220 (3.016–3.337) | 3.082 (2.665–3.489) |
| Buffered, shell and G | 8.369 (8.041–9.893) | 10.145 (9.705–10.824) | 9.450 (8.596–9.969) |
| Cascade, C | 9.521 (8.937–10.523) | 10.417 (9.516–11.820) | 9.837 (9.384–11.027) |
| Cascade, shell and G | 24.198 (23.860–24.572) | 25.261 (23.951–30.136) | 26.021 (23.560–35.304) |

Each batch drains 512 full queues. Divide elapsed ticks by 24 MHz and
8,192 messages. The buffered batch starts with all endpoints listed,
with no attachments or pending sends. The cascade starts with one
endpoint. Every message carries one grant. The last message in each
queue is pending and carries the only RECV on the next endpoint if
there is one. All other grants are charged Space snapshots.

Timing includes one indirect call per batch, the worklist, bookkeeping
and recording effects. Setup and byte comparison are outside the timer.
The C reference follows the discard loop with Bedrock’s queue and
accounting operations. The shell calls G separately for each action.
Neither runner delivers events to cells, wakes waiters, unbinds objects
or frees pairs.

Across 30 sample pairs per case the median within-pair G/C time ratio
was 3.00 (2.22–3.50) for buffered messages and 2.53 (2.23–3.32) for
the cascade. The shell with G took longer in all 60 pairs. The live
path stays in C. No budget changed.

Linked calls and Clang 23.1.5 static frame reports bound returning
paths. The C loop uses 112 stack bytes and the shell uses 160. Both
add 48 for `release_cap` and at most 16 for either `share_sub` or
`object_release`, giving 176 and 224 bytes respectively. The G leaf
runs separately, with 32 stack bytes and 1,100 instruction bytes.
The bounds exclude the timer, ABI probe and fatal diagnostics.
