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
| Buffered, C | 3.316 (3.036–4.379) | 3.255 (2.960–3.438) | 3.248 (3.092–7.640) |
| Buffered, shell and G | 9.199 (8.728–16.337) | 9.509 (8.870–10.412) | 9.575 (8.667–10.401) |
| Cascade, C | 11.472 (9.944–19.709) | 11.347 (10.254–22.710) | 10.724 (9.730–21.367) |
| Cascade, shell and G | 24.890 (23.788–36.184) | 26.014 (23.956–27.334) | 25.119 (22.832–27.903) |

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
was 2.92 (1.13–4.58) for buffered messages and 2.32 (1.08–3.16) for
the cascade. The shell with G took longer in all 60 pairs. The live
path stays in C. No budget changed.

Linked calls and Clang 23.1.5 static frame reports bound returning
paths. The C loop uses 112 stack bytes and the shell uses 160. Both
add 48 for `release_cap` and at most 16 for either `share_sub` or
`object_release`, giving 176 and 224 bytes respectively. The G leaf
runs separately, with 32 stack bytes and 1,100 instruction bytes.
The bounds exclude the timer, ABI probe and fatal diagnostics.
