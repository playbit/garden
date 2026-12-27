# 2026-12-26, clone through Space admission, ns per submission

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB host pages.
Virtualization.framework, nesting off, Linux 7.3.3, 4 KiB guest pages,
one vCPU, 512 MiB. [Track C](../bedrock_plan.md#space-clone-admission)
on 64b8a7a41 with this change. [Run it](../running.md#bedrock-conformance-and-proofs).

Three boots of the same ARM64 executable, ten pairs per case per boot.
C ran first in odd pairs and the shell with G first in even pairs.
Each entry gives the median and range, including scheduling delays.

| Case and path | First boot | Second boot | Third boot |
|---|---:|---:|---:|
| Exact fit, C | 10.033 (9.641–10.205) | 9.877 (9.718–10.110) | 9.501 (9.241–9.824) |
| Exact fit, shell and G | 16.766 (16.227–17.227) | 16.921 (16.176–17.293) | 15.651 (14.991–16.807) |
| Payer short, C | 10.335 (9.986–10.532) | 10.249 (9.999–15.609) | 9.833 (9.518–10.183) |
| Payer short, shell and G | 16.987 (16.007–17.566) | 17.210 (16.608–19.348) | 16.109 (14.849–17.551) |
| Parent short after growth, C | 612.349 (547.841–672.859) | 591.376 (575.038–619.476) | 559.029 (505.407–631.935) |
| Parent short after growth, shell and G | 620.715 (550.044–667.336) | 618.673 (579.051–651.093) | 555.178 (516.805–621.722) |

Both paths use the same indirect call site and check a Space SNAPSHOT
request from lookup through admission. One object costs 192 bytes in
this fixture, including 24 bytes of side tables. The first two cases
have one slot free. The first leaves 192 bytes at both levels, the
second 191 at the payer and 192 at the parent. The third grows the
table by 13 KiB, leaving 192 at the payer and 191 at the parent.
Divide elapsed ticks by 24 MHz and 1,048,576 submissions for the first
two cases or 16,384 for the third. The growth timer includes restoring
the table header and share counts and rewriting the slots and records.

Across 30 pairs per case the median within-pair G/C ratios were 1.69
(1.59–1.78), 1.65 (1.24–1.82) and 1.02 (0.85–1.18) respectively.
The shell and G took longer in all free-slot pairs and 20 of 30 growth
pairs. The timers exclude ring traffic, locking, stack reclamation,
machine recounts and capability installation. Keep the live path in C.
No budget changed.

Linked calls and Clang 23.1.5 static frame reports bound the returning
paths from the indirect call. Each admission wrapper adds 80 bytes to
the [reservation path](bedrock-reserve.md), for at most 256 bytes in C
and 224 for the shell and G. The budget read, G decision and possible
reclamation check follow reservation and each uses at most 16 bytes
beyond the wrapper in this executable. The admission leaf has 184
instruction bytes and a 16-byte stack frame. The bounds exclude the
timer, ABI probe and fatal diagnostics.
