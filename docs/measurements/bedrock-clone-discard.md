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
| Chain, C | 10.479 (8.250–11.625) | 9.542 (9.000–10.875) | 9.604 (8.417–11.000) |
| Chain, shell and G | 17.062 (13.667–36.833) | 16.812 (13.542–18.792) | 15.812 (14.375–17.958) |
| Mixed, C | 6.104 (5.833–7.125) | 7.896 (6.292–45.000) | 6.938 (5.833–9.542) |
| Mixed, shell and G | 9.667 (9.458–11.875) | 12.583 (9.917–15.167) | 12.375 (10.333–13.833) |

Across 30 pairs per case the median within-pair G/C time ratio was
1.66 (1.29–4.02) for the chain and 1.64 (0.34–1.97) for mixed.
The shell with G took longer in 30 and 29 pairs respectively.
Live Bedrock stays in C.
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
slots and queued Space grants. The binding and object owners have
separate shares under the same parent. The C drop frame is 48 bytes, giving
a bound of 320 bytes. The shell bound remains 672 bytes. Across the
same boots the median within-pair ratios were 1.69 (1.09–2.11) for
the chain and 1.67 (1.36–2.10) for mixed.
