# 2026-12-26, capability drop and uncharging, ns per submission

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB host pages.
Virtualization.framework, nesting off, Linux 7.3.3, 4 KiB guest pages,
one vCPU, 512 MiB. [Track C](../bedrock_plan.md#capability-drop-and-uncharging)
on c2d905eb7 with this change. [Run it](../running.md#bedrock-conformance-and-proofs).

Three boots of the same ARM64 executable, ten pairs per case per boot.
C ran first in odd pairs and the shell with G first in even pairs.
Each entry gives the median and range, including scheduling delays.

| Case and path | First boot | Second boot | Third boot |
|---|---:|---:|---:|
| Space SNAPSHOT, C | 12.117 (11.957–14.643) | 12.196 (12.065–12.468) | 12.168 (11.988–12.574) |
| Space SNAPSHOT, shell and G | 18.042 (17.747–43.031) | 18.149 (17.859–23.986) | 17.813 (17.751–18.070) |
| Memory READ, C | 8.519 (8.426–8.881) | 8.485 (8.338–19.216) | 8.542 (8.385–8.740) |
| Memory READ, shell and G | 15.094 (14.841–22.914) | 14.982 (14.670–15.471) | 15.000 (14.844–15.148) |

Both runners start with the same full 32,768-slot table. They drop
slots 2 through 32,767 in order, leaving the source in slot one.
Each Space clone returns one object to the payer and 192 bytes to
its parent, including 24 bytes of side tables. Memory clones have no
charge. Divide elapsed ticks by 24 MHz and 32,766 submissions. Both
timers include forming the handles, the same indirect call site and
checking the results. Setup, prediction and final byte comparison are
outside the timer. The trial excludes ring traffic, locking, revoking
mappings, loan returns, discarding messages and object destruction.

Across 30 pairs per case the median within-pair G/C ratios were 1.48
(1.40–3.33) for Space and 1.76 (0.78–2.68) for Memory. The shell and G
took longer in all 30 Space pairs and 29 Memory pairs. The live path
stays in C. No budget changed.

Linked calls and Clang 23.1.5 static frame reports bound returning
paths including Channel receiver removal. The C adapter uses 64 bytes
and the shell uses 128 including its private record. Each adds at most
32 for `drop_detach` and 32 for `endpoint_leave`, giving totals of 128
and 192 bytes respectively. The G drop function runs before detachment
and uses 16 stack bytes and 920 instruction bytes. Bounds exclude the
timer, ABI probe and fatal diagnostics.
