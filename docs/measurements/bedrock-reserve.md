# 2026-12-26, clone through slot reservation, ns per submission

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB host pages.
Virtualization.framework, nesting off, Linux 7.3.3, 4 KiB guest pages,
one vCPU, 512 MiB. [Track C](../bedrock_plan.md#reserving-one-clone-slot)
on 5fc6853bf with this change. [Run it](../running.md#bedrock-conformance-and-proofs).

Each boot ran ten pairs per case, C first in odd pairs, G first in even
pairs. The three boots ran the same ARM64 executable. Times are medians
with ranges, including any scheduling delays.

| Case and path | First boot | Second boot | Third boot |
|---|---:|---:|---:|
| Free slot, C | 3.198 (3.127–3.743) | 3.573 (3.473–4.227) | 3.884 (3.728–4.181) |
| Free slot, shell and G | 9.014 (8.122–9.517) | 9.577 (9.067–10.902) | 10.783 (9.862–10.995) |
| Machine refuses, C | 9.621 (9.123–10.357) | 9.375 (8.707–9.718) | 10.040 (9.707–10.384) |
| Machine refuses, shell and G | 17.520 (15.652–19.258) | 17.259 (16.747–19.548) | 19.005 (18.409–19.748) |
| Grow, C | 547.117 (489.314–622.965) | 528.534 (478.442–601.512) | 554.230 (512.627–597.107) |
| Grow, shell and G | 566.397 (500.193–634.534) | 541.177 (475.670–571.554) | 534.289 (521.612–639.094) |

Both paths check the same Space SNAPSHOT submission through the same
indirect call site. Lookup and rights pass. The first case has one slot
free. The other two fill the first step and leave exactly one step of
room in the payer and its parent. The fixture supplies the machine's
answer. Divide elapsed ticks by 24 MHz and 1,048,576 submissions for
the first two cases, 16,384 for growth. The growth timer includes
restoring the table header and share counts for each iteration and
rewriting the same 13 KiB of slots and receiver records.

Across 30 pairs per case, median within-pair G/C ratios were 2.72
(2.41–3.04) for a free slot, 1.87 (1.67–2.15) for refusal and 1.00
(0.81–1.30) for growth. G took longer in all pairs for the first two
cases and 15 of 30 for growth. Neither timer exercises ring traffic,
locking, stack eviction, a machine recount or installing a capability.
Keep C on the live path. No budget changed.

The linked code and Clang 23.1.5 static frame reports bound returning
paths from the indirect call. C uses at most 176 bytes, 48 for the
caller, 64 for `cell_cap_grow` and 64 for `cap_table_grow`. The shell
and G use at most 144 bytes, 80 for the shell plus 64 for the same
table growth. The four G functions each use 16 bytes and return before
the next call. The new reservation function has 256 instruction bytes.
Bounds exclude the timing loop, ABI probe and fatal diagnostics.
