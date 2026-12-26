# 2026-12-26, reading checked G constants, bytes and latency

**Try the in-process reader in the next editing experiment.** For one
Clock reader it added 310,336 linked bytes to a tiny caller and took
62 µs at the median for a warm edit. A supplied cell kept the caller
small but added a second binary, startup and a round trip. With two
copies of the same caller, sharing one checker saved 253,952 resident
bytes over local checking and roughly doubled median warm latency.
The smaller binary still needs substantial temporary space.

This measures the frontend trial in [A9](../lang_plan.md#reading-checked-constants-as-data)
and [N8.3](../native_compiler_plan.md#n83-check-types-specialize-and-derive-requirements).
[Harness and exact inputs](../../tools/checked-scalars/README.md).
Garden at `9e0bc5035`, Apple M4 Pro Mac mini, macOS 27.0.1, 16 KiB host
pages, Virtualization.framework, four vCPUs, 2,048 MiB, Garden Linux
7.3.3 with 4 KiB pages, EL0 processes, no nesting. Incognito store.
The timing run started and ended at one-minute host loads of 7.33
and 7.06 on 14 logical CPUs. One VM per placement, in table order.
Treat tails on the shared host cautiously. No Pi, Home, storage or UI timing.

## What links

Each row counts flat binary bytes and the `fn sys.compiler.*` entries
in the G check traversal, including specializations. Stacks are static
G data stack slots. The peer driver and init are outside the comparison.

| Program | Binary bytes | Compiler entries | Stacks |
|---|---:|---:|---:|
| Tiny caller with an empty result | 79,196 | 0 | 3 |
| Whole in the caller | 1,072,724 | 640 | 61 |
| Local in the caller | 389,532 | 234 | 33 |
| Supplied cell's caller | 85,532 | 0 | 3 |
| Supplied checker | 382,300 | 234 | 33 |

The two supplied binaries total 467,832 bytes. The driver pins both
programs. Only the driver has a peer. Each client receives a channel
writer. The checker receives a request reader, a readiness writer and
no other service. Each read sends a frozen copy of the bytes and a
reply writer. The caller keeps its original immutable input through
enumeration.

```mermaid
flowchart LR
  F["35 bytes of Clock.g"] -->|"Whole"| W["unit.check_unit and check_root"]
  F -->|"Local borrow"| L["Scalar expression walk"]
  F -->|"Request to supplied cell"| L
  W -->|"instance.body"| C["Ordered constants and fold.constant"]
  L -->|"Shared type and operand helpers"| C
  C -->|"Every declaration checked"| R["Signed −480 and source spans"]
  C -->|"Error anywhere"| E["Diagnostics only"]
```

Whole already omits SSA, target code generation and linking. The local
and supplied versions drop `unit.check_root`, `instance.body`, the
program reachability pass, moves, holds, validation, shape and routes
passes. They still reach all 63 parser entries, 38 instance entries,
33 type entries, 25 unit entries, 21 fold entries, 16 lexer entries,
decimal support, diagnostics, binding, name lookup, snapshot namespaces
and `placement.key`. In particular, `resolve.reach` still marks name
dependencies. Shared type routines still know about signatures and
fields. The only placement entry is a diagnostic helper. In the local
ELF, `f_body` takes a Parser and Input. It is `parse.body`. The linked
`f_scalar_body` replaces the general body checker. Inspect the closure
and emitted C alongside the symbols because names shorten and LLVM
inlines helpers.

Two parity checks illustrate the cost of a separate walk. Whole checks
the built-in point type even in a file of constants. It rejects
`const MonoTime int = 1` without a source location. Reusing that check
interns a type that also needs normalization for diagnostics such as
`2.5step` with `const step int = 3`. With a missing name in the same
file, the error site also depends on which constant the compiler last
tried to fold. The smaller reader uses the same numeric preparation
step in first-use order, then checks the clock type and normalizes.

## Resident backing and peak scratch

Measured bytes. One separate residency boot per row and client count.
Run Clock, Appearance and the reference variant, each followed by its
edit, then close the callers. A measurement-only link wrapper samples
each cell after reaping and before releasing its RAM. Count resident
backing with Bedrock's mincore helper, including the native stack and
boot state. Sum private backing and count each shared binary prefix
once by object identity. Check the sizes of the reaped binaries against
the actual builds. These are sums of exit observations. They exclude
external Memory objects, kernel tables, launcher, shared runtime,
supervisor, driver and init. They do not measure peak process RSS.

| Placement | One caller, total | Two callers, total | Shared prefix counted once |
|---|---:|---:|---:|
| Empty | 221,184 | 385,024 | 77,824 |
| Whole | 2,744,320 | 4,444,160 | 1,069,056 |
| Local | 1,089,536 | 1,814,528 | 389,120 |
| Supplied, checker included | 1,343,488 | 1,560,576 | 81,920 + 380,928 |

Another build measures the high water of pool pages taken since entry
to the first check plus live requested Memory bytes. Sample after each
stack fault and successful Memory creation. This counts data stack
grants, group tables, output and checker objects. It excludes the
native call stack and Memory objects created outside the check for
transport. The pool can grant up to 256 pages
on sequential growth. A grant can far exceed what was touched.
Do not add these figures to resident bytes.

| Peak scratch per checker, bytes | Clock, Appearance or reference | 64 declarations |
|---|---:|---:|
| Whole, one or either concurrent caller | 5,578,752 | 7,528,448 |
| Local, one or either concurrent caller | 5,296,128 | 8,249,344 |
| Supplied, either request | 5,296,128 | 8,249,344 |

Each document starts a fresh group. The supplied checker keeps the
first baseline for the second read, including any retained pool pages.
It freezes the checked buffer directly for the reply. The
64-declaration case uses `V0` through `V63` with matching integer values.
Other files within the 4,096-byte limit may need more space. **Estimate** for two simultaneous local checks of
the small documents, 10,592,256 bytes by summing their peaks. The
experiment did not sample the simultaneous maximum.

## Startup and edits

All pairs below are median / nearest-rank p95 in µs from the guest
architectural counter. Startup runs from before channel setup and spawn
to readiness of the group, serially including the checker when supplied.
There are 63 fresh groups per column per placement. VM boot, peer I/O
and loading the test selection precede the interval.

| Startup | One caller | Two callers |
|---|---:|---:|
| Empty | 260.33/304.75 | 438.08/534.12 |
| Whole | 319.08/984.38 | 525.00/1465.29 |
| Local | 278.12/959.33 | 469.67/612.54 |
| Supplied | 537.58/1298.33 | 714.12/1548.71 |

Per document, 21 fresh groups, one first read and ten subsequent edits
alternating the original and changed bytes. Change −8 to −7 or ACCENT
from 0x2F6FD0 to 0xFF0000. Reference is Appearance with HIGHLIGHT set
to ACCENT. Alternate one and two callers. Cold means the first request
in each new caller. In the supplied pair one request reaches a fresh
checker and the other waits for that same checker. Both are included.
All 21 cold and 210 warm pairs per document per placement overlapped
at the callers. Paired rows pool 42 cold and 420 warm caller observations.
The single rows have 21 and 210.

Total starts with the pinned slice and ends with the complete encoded
answer or error, before formatting the test report. Check includes
admission, parsing, checking, folding and emitting typed rows. Rest
is total minus check **per request**. For supplied this includes
copies, Memory and channel operations, queueing and scheduling. For
Whole and local it is the calling and timing overhead. The short
rendezvous before a pair and the host test exchange are excluded.

| Placement | Callers | File | Cold total | Warm total | Cold check | Warm check | Cold rest | Warm rest |
|---|---:|---|---:|---:|---:|---:|---:|---:|
| whole | 1 | clock | 676.17/783.21 | 83.19/101.29 | 676.08/783.17 | 83.17/101.21 | 0.08/0.12 | 0.08/0.12 |
| whole | 1 | appearance | 735.29/802.58 | 135.50/162.58 | 735.25/802.54 | 135.46/162.54 | 0.08/0.12 | 0.08/0.12 |
| whole | 1 | reference | 727.92/921.79 | 137.94/163.17 | 727.88/921.71 | 137.85/163.04 | 0.08/0.12 | 0.08/0.12 |
| whole | 2 | clock | 1286.83/1941.42 | 149.40/204.88 | 1286.73/1941.33 | 149.25/204.79 | 0.12/0.25 | 0.08/0.21 |
| whole | 2 | appearance | 1576.33/2062.21 | 207.75/266.62 | 1576.19/2062.08 | 207.71/266.46 | 0.12/0.25 | 0.08/0.17 |
| whole | 2 | reference | 1522.60/1923.54 | 207.98/265.12 | 1522.48/1923.42 | 207.92/264.92 | 0.12/0.21 | 0.08/0.17 |
| local | 1 | clock | 338.54/401.50 | 62.27/79.96 | 338.46/401.25 | 62.19/79.83 | 0.08/0.17 | 0.08/0.12 |
| local | 1 | appearance | 345.00/403.54 | 73.67/94.92 | 344.96/403.50 | 73.62/94.88 | 0.08/0.12 | 0.08/0.12 |
| local | 1 | reference | 358.71/403.58 | 66.10/91.46 | 358.71/403.50 | 66.04/91.33 | 0.04/0.12 | 0.08/0.12 |
| local | 2 | clock | 709.90/1007.25 | 131.21/197.00 | 708.29/1007.12 | 131.12/196.92 | 0.08/0.21 | 0.08/0.17 |
| local | 2 | appearance | 668.58/987.75 | 131.40/191.67 | 668.48/987.58 | 131.33/191.54 | 0.12/0.21 | 0.08/0.17 |
| local | 2 | reference | 800.08/1163.21 | 134.98/207.83 | 799.98/1163.08 | 134.90/206.58 | 0.08/0.17 | 0.08/0.17 |
| remote | 1 | clock | 425.42/497.21 | 133.42/167.25 | 348.54/403.08 | 69.10/83.08 | 81.75/99.58 | 63.71/84.96 |
| remote | 1 | appearance | 439.33/487.50 | 136.88/180.88 | 356.92/404.79 | 77.44/94.71 | 81.50/91.33 | 62.54/87.00 |
| remote | 1 | reference | 440.42/476.04 | 138.73/184.17 | 353.21/388.62 | 78.02/101.38 | 80.58/93.50 | 62.67/84.46 |
| remote | 2 | clock | 595.17/758.33 | 250.27/405.88 | 265.46/384.00 | 87.31/169.42 | 340.85/612.88 | 164.56/258.67 |
| remote | 2 | appearance | 617.00/876.88 | 256.67/407.12 | 277.71/418.96 | 90.85/179.96 | 393.15/668.12 | 173.19/246.71 |
| remote | 2 | reference | 610.52/737.29 | 262.65/434.88 | 275.44/389.17 | 97.12/179.00 | 348.15/579.67 | 174.58/264.21 |

## What would change the choice

Two cold requests reached the supplied checker in succession, so the
second could reuse pages. Supplied had a lower median cold total for
pairs on all three files. Local won on warm edits and single reads.

Keep Whole as the parity control. The smaller reader shares arithmetic
and grammar, but its separate expression walk and name traversal can
drift. If they cannot stay aligned as G evolves, prefer extracting a
common walk before shipping. Retest with the real editor's memory
budget. A hard per-app limit, several different callers unable to share
binary pages, a checker already running, or a requirement to isolate
checker faults would favor a supplied cell. Test those cases and queue
delays before choosing a service. Passing checked values to a display
can avoid carrying any checker there.

No production code disappears in this trial. Both existing text readers,
writers and compatibility obligations remain. The application still
chooses names, helper rules, types, offset limits, RGB limits, contrast
and when to replace a usable document. This comparison cannot establish
a net saving for Home or a change of stored format.
