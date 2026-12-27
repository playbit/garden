# 2026-12-26, lookup and clone rights, ns per submission

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB host pages.
Virtualization.framework, nesting off, Linux 7.3.3, 4 KiB guest pages,
one vCPU, 512 MiB. [Track C](../bedrock_plan.md#lookup-and-clone-rights-together)
on 937c37053 with this change. [Run it](../running.md#bedrock-conformance-and-proofs).

| Path | Code bytes | Stack bytes on return paths | First boot, median (range) | Second boot, median (range) |
|---|---:|---:|---:|---:|
| C, Clang 23.1.5, Bedrock flags | 312 | 0 | 4.016 (3.907–6.292) | 3.992 (3.621–4.231) |
| C shell and native ARM64 G | 1,052 | 64 | 10.846 (10.309–11.794) | 10.525 (9.961–12.195) |

Each sample runs the same 1,620 ring requests in order 8,192 times,
calling through one indirect call site and counting rights refusals.
Each row has a distinct synthetic handle and object. All lookups in
the timer succeed. Per pass, 415 requests may proceed to reservation
and 1,205 fail the rights check. The stale handles, directed tests,
ABI probe and state comparisons run outside the timer.

Divide elapsed ticks by 24 MHz and 13,271,040 submissions. Ten pairs
per boot, C first in odd pairs, G first in even pairs. The second boot
reused the executable. Across the 20 pairs the median within-pair G/C
ratio was 2.66 (1.73–3.37). G took longer in every pair. These times
include scheduling delays and exclude ring traffic, locking, reservation,
accounting and installation. The live path and budget are unchanged.

Clang reports a 16-byte frame for the C reference. The linked code
adjusts SP only to report a broken object table, after all normal
returns. The 48-byte shell (324 code bytes) calls the G index, match
and rights checks (192, 180 and 356 code bytes) in sequence. Each uses
16 stack bytes. Stack figures exclude the caller and fatal diagnostics.
