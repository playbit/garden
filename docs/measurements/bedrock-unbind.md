# 2026-12-27, mailbox unbinding, µs per 96 tables

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB host pages.
Virtualization.framework, nesting off, Linux 7.3.3, 4 KiB guest pages,
one vCPU, 512 MiB. [Track C](../bedrock_plan.md#bounded-mailbox-unbinding)
on 5f0aaab5d with this change. [Run it](../running.md#bedrock-conformance-and-proofs).

Both batches pop all 96 lists, paid alternately by two shares with
the same parent. Each short list holds one catalog READ. Each full
list repeats catalog READ, Space READ and pager SEND 20 times. The
shell makes 193 and 5,857 G calls respectively, including the stop.

Three boots of the same isolated executable. Each entry gives the median
and range of ten samples. C went first in odd pairs and the shell with G
first in even pairs. Divide 24 MHz counter ticks by 24 for microseconds.

| Holds per table and path | First boot | Second boot | Third boot |
|---|---:|---:|---:|
| 1, C | 1.292 (1.208–2.458) | 1.792 (1.208–2.833) | 1.604 (1.208–2.500) |
| 1, shell and G | 2.438 (2.000–4.625) | 2.771 (2.125–4.708) | 2.479 (2.083–3.375) |
| 60, C | 19.167 (18.875–19.958) | 19.958 (18.708–33.000) | 20.000 (19.000–39.958) |
| 60, shell and G | 45.938 (42.542–58.667) | 49.875 (44.833–1,088.292) | 47.667 (45.583–70.917) |

Each timer covers one indirect call, including copying the lists,
repaying charges, releasing holds and recording effects. Fixture
restoration and byte comparison are outside the timer. Neither path
runs store callbacks, delivers to the peer or frees endpoint pairs.

Across 30 pairs per case, the median within-pair G/C ratio was 1.58
(0.85–3.47) for short lists and 2.38 (1.19–57.40) for full lists.
The shell with G took longer in 25 and 30 pairs respectively. The
ranges include scheduling delays and the 26,119-tick sample on the
second boot. Live unbinding stays in C. No budget changed.

Clang 23.1.5 static frame reports and linked calls bound returning
paths. The C loop uses 112 bytes and the shell uses 192. Both add
at most 16 for either `share_sub` or `object_release`. The G leaf
runs separately with 16 stack bytes and 804 instruction bytes.
`memcpy` uses no stack. The bounds are 128 bytes for C and 208 for
the shell with G, excluding the timer, ABI probe and fatal diagnostics.
