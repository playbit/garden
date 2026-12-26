# 2026-12-25, freestanding CAP_CLONE rights, ns per decision

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB host pages.
Virtualization.framework, nesting off, Linux 7.3.3, 4 KiB guest pages,
one vCPU, 512 MiB. [Track C](../bedrock_plan.md#a-freestanding-rights-check)
on d2b18baeb with this change. [Run it](../running.md#bedrock-conformance-and-proofs).

| Decision | Code bytes | Frame bytes | First boot, median (range) | Second boot, median (range) |
|---|---:|---:|---:|---:|
| C, Clang 23.1.5, Bedrock flags | 120 | 0 | 2.219 (1.790–8.109) | 3.215 (1.879–8.026) |
| G, native ARM64 | 356 | 16 | 5.206 (3.144–23.152) | 8.417 (5.117–13.451) |

Ten pairs per boot, C first in odd pairs, G first in even pairs. Each
sample runs the same 1,620 decisions from the 32 ring seeds in order
8,192 times. Divide elapsed ticks by 24 MHz and 13,271,040 decisions.
The common loop loads the arguments, calls through a function pointer
and counts refusals. The C adapter constructs the source and submission
for the production check. Clang eliminates both records. G saves FP
and LR. Both functions are leaves. Frame sizes exclude the caller.

All 20 pairs completed. G took longer in every pair. The median of the
20 within-pair G/C ratios was 2.03 (1.05–12.93). The host was busy,
including a concurrent native compiler suite on the second run. These
are elapsed times subject to scheduling delays. The result warrants
keeping C on the live path. It sets no new budget.

There is no ring traffic, lookup, installation or drop in either timer.
The [C0 pair](sv-c0-cap-pair.md) included different work on the two sides.
This comparison measures only the decision before reservation. It cannot
predict a live clone's cost.
