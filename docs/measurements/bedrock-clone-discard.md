# 2026-12-30, clone and two drops, µs per stream

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB host pages.
Virtualization.framework, nesting off, Linux 7.3.3, 4 KiB guest pages,
one vCPU, 512 MiB. [Track C](../bedrock_plan.md#clone-through-pair-teardown)
on f14842939 with this change. [Run it](../running.md#bedrock-conformance-and-proofs).

The [120-queue chain](bedrock-close.md) starts with a duplex slot
with DUPLICATE. Both paths clone into free slot 2, drop slot 1 and
drop the handle returned by clone. Each successful drop runs all
three mailbox passes and requests a store notification.

- **Chain** clones RECV. Dropping the source offers peer 3. Dropping
  the clone drains 120 queues, unbinds two tables and frees 120 pairs.
- **Mixed** clones SEND at the last generation. Dropping the source
  drains 60 queues and unbinds both tables. The clone keeps the first
  pair until the second drop. A dormant receiver protects the remaining
  60 queues and an outside sender keeps the discarded pair 4 and 5.

Three boots of one executable. Each entry gives the median and range of
ten samples at 24 ticks per µs. C ran first in odd pairs and the shell
with G in even pairs. One timed call covers all three requests including
building the two drop submissions, recording effects and clearing the two
64 KiB pool units. Fixture setup, byte comparison and callback delivery
are outside the timer. Scheduling delays are included.

| Case and path | First boot | Second boot | Third boot |
|---|---:|---:|---:|
| Chain, C | 10.438 (9.125–12.125) | 9.208 (7.333–10.208) | 9.958 (8.417–10.958) |
| Chain, shell and G | 17.479 (16.875–83.875) | 17.083 (13.500–18.833) | 15.542 (13.667–20.875) |
| Mixed, C | 7.688 (6.417–8.667) | 5.979 (5.417–6.333) | 7.542 (6.625–8.583) |
| Mixed, shell and G | 13.146 (11.833–16.458) | 9.792 (9.125–10.917) | 12.562 (11.167–15.708) |

Across 30 pairs per case the median within-pair G/C time ratio was
1.70 (1.43–7.83) for the chain and 1.71 (1.38–2.32) for mixed.
The shell with G took longer in every pair. Live Bedrock stays in C.
No timing budget changed.

## Returning stack bounds

The linked calls and Clang 23.1.5 static frames give 32 bytes for
each driver. Clone returns before either drop. Its C caller uses
16 bytes, `op_cap_clone` 80 and its deepest checked callees at most
48 + 48. The shell uses 176 bytes plus at most 48 for a callee.
Growth beyond one step terminates this trial.

The first drop keeps the driver frame. The second is a tail call
after the frame is restored. With the [three passes](bedrock-mailbox.md#returning-stack-bounds),
the larger bounds are 32 + 48 + 272 = 352 bytes in C and
32 + 144 + 528 = 704 bytes with G. These exclude the timer, ABI
probe and fatal diagnostics.

The earlier single-drop cases now use the caller's share for both
slots and queued Space grants. The C drop frame is 48 bytes, giving
a bound of 320 bytes. The shell bound remains 672 bytes. Across the
same boots the median within-pair ratios were 1.70 (1.30–2.60) for
the chain and 1.73 (1.35–2.28) for mixed.
