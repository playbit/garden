# 2026-12-25, freestanding capability lookup, ns per lookup

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB host pages.
Virtualization.framework, nesting off, Linux 7.3.3, 4 KiB guest pages,
one vCPU, 512 MiB. [Track C](../bedrock_plan.md#bounded-capability-lookup)
on 8ca588356 with this change. [Run it](../running.md#bedrock-conformance-and-proofs).

| Path | Code bytes | Stack bytes | First boot, median (range) | Second boot, median (range) |
|---|---:|---:|---:|---:|
| C cap_lookup, Clang 23.1.5, Bedrock flags | 116 | 0 | 2.260 (1.500–3.111) | 1.902 (1.485–3.242) |
| C shell and native ARM64 G | 588 | 64 | 6.420 (5.392–7.057) | 8.093 (6.626–9.211) |

Both paths use the same indirect call site, table and 20 requests
in order, five hits and 15 refusals. Each sample repeats the sequence
524,288 times, counting refusals. Divide elapsed ticks by 24 MHz and
10,485,760 lookups. Ten pairs per boot, C first in odd pairs, G first
in even pairs. The second boot reused the same executable.

The G path includes the C shell (216 code bytes, 48 stack bytes),
the index check (192, 16) and, for a valid index and handle shape,
the match (180, 16). The two G frames never overlap. Stack bounds
cover hits and refusals. They exclude the timing loop, ABI probe and
fatal diagnostics for a broken compiler contract.

The shell and G took longer in all 20 pairs. The median within-pair
G/C ratio was 3.48 (2.06–5.47). These are elapsed times on a small
repeated working set, subject to host scheduling. Neither timer
includes lock acquisition, ring traffic or changing the table. Keep
the live lookup in C. No budget changed.
