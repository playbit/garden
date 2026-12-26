# 2026-12-26, reading checked G constants, bytes and latency

**Try the in-process reader in the next editing experiment.** For one
Clock reader it added 307,624 linked bytes to a tiny caller and took
63 µs at the median for a warm edit. A supplied cell kept the caller
small but added a second binary, startup and a round trip. With two
copies of the same caller, sharing one checker saved 266,240 resident
bytes over local checking and roughly doubled median warm latency.
The smaller binary still needs substantial temporary space.

This measures the frontend trial in [A9](../lang_plan.md#reading-checked-constants-as-data)
and [N8.3](../native_compiler_plan.md#n83-check-types-specialize-and-derive-requirements).
[Harness and exact inputs](../../tools/checked-scalars/README.md).
Garden at `9e0bc5035`, Apple M4 Pro Mac mini, macOS 27.0.1, 16 KiB host
pages, Virtualization.framework, four vCPUs, 2,048 MiB, Garden Linux
7.3.3 with 4 KiB pages, EL0 processes, no nesting. Incognito store.
The timing run started and ended at one-minute host loads of 12.66
and 14.05 on 14 logical CPUs. One VM per placement, in table order.
Treat tail differences cautiously. No Pi, Home, storage or UI timing.

## What links

Each row counts flat binary bytes and the `fn sys.compiler.*` entries
in the G check traversal, including specializations. Stacks are static
G data stack slots. The peer driver and init are outside the comparison.

| Program | Binary bytes | Compiler entries | Stacks |
|---|---:|---:|---:|
| Tiny caller with an empty result | 79,164 | 0 | 3 |
| Whole in the caller | 1,072,532 | 639 | 62 |
| Local in the caller | 386,788 | 230 | 34 |
| Supplied cell's caller | 85,452 | 0 | 3 |
| Supplied checker | 379,724 | 230 | 34 |

The two supplied binaries total 465,176 bytes. The driver pins both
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
passes. They still reach all 63 parser entries, 36 instance entries,
33 type entries, 25 unit entries, 20 fold entries, 16 lexer entries,
decimal support, diagnostics, binding, name lookup, snapshot namespaces
and `placement.key`. In particular, `resolve.reach` still marks name
dependencies. Shared type routines still know about signatures and
fields. The only placement entry is a diagnostic helper. In the local
ELF, `f_body` takes a Parser and Input. It is `parse.body`. The linked
`f_scalar_body` replaces the general body checker. Inspect the closure
and emitted C alongside the symbols because names shorten and LLVM
inlines helpers.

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
| Empty | 221,184 | 380,928 | 77,824 |
| Whole | 2,756,608 | 4,468,736 | 1,069,056 |
| Local | 1,097,728 | 1,830,912 | 385,024 |
| Supplied, checker included | 1,347,584 | 1,564,672 | 81,920 + 376,832 |

Another build measures the high water of pool pages taken since entry
to the first check plus live requested Memory bytes. Sample after each
stack fault and successful Memory creation. This counts data stack
grants, group tables, output and checker objects. It excludes the
native call stack and transport. The pool can grant up to 256 pages
on sequential growth. A grant can far exceed what was touched.
Do not add these figures to resident bytes.

| Peak scratch per checker, bytes | Clock, Appearance or reference | 64 declarations |
|---|---:|---:|
| Whole, one or either concurrent caller | 5,578,752 | 7,528,448 |
| Local, one or either concurrent caller | 5,296,128 | 8,249,344 |
| Supplied, first request | 5,296,128 | 8,249,344 |
| Supplied, second request of the pair | 5,304,320 | 9,302,016 |

Each document starts a fresh group. The supplied checker keeps the
first baseline for the second read, including retained pages. The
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
| Empty | 235.96/911.25 | 392.67/436.67 |
| Whole | 397.88/1126.96 | 704.96/759.46 |
| Local | 294.38/1096.67 | 506.46/563.96 |
| Supplied | 538.54/1421.17 | 700.88/1544.54 |

Per document, 21 fresh groups, one first read and ten subsequent edits
alternating the original and changed bytes. Change −8 to −7 or ACCENT
from 0x2F6FD0 to 0xFF0000. Reference is Appearance with HIGHLIGHT set
to ACCENT. Alternate one and two callers. Cold means the first request
in each new caller. In the supplied pair one request reaches a fresh
checker and the other waits for that same checker. Both are included.
The 21 cold and 210 warm pairs per document overlapped at the callers
in all three placements. Paired rows pool 42 cold and 420 warm caller
observations. The single rows have 21 and 210.

Total starts with the pinned slice and ends with the complete encoded
answer or error, before formatting the test report. Check includes
admission, parsing, checking, folding and emitting typed rows. Rest
is total minus check **per request**. For supplied this includes
copies, Memory and channel operations, queueing and scheduling. For
Whole and local it is the calling and timing overhead. The short
rendezvous before a pair and the host test exchange are excluded.

| Placement | Callers | File | Cold total | Warm total | Cold check | Warm check | Cold rest | Warm rest |
|---|---:|---|---:|---:|---:|---:|---:|---:|
| whole | 1 | clock | 585.75/742.38 | 85.15/94.71 | 585.62/742.29 | 85.04/94.62 | 0.08/0.12 | 0.08/0.12 |
| whole | 1 | appearance | 627.71/764.21 | 131.79/159.96 | 627.62/764.08 | 131.71/159.88 | 0.08/0.12 | 0.08/0.12 |
| whole | 1 | reference | 642.58/687.00 | 129.54/160.71 | 642.50/686.96 | 129.48/160.58 | 0.08/0.12 | 0.08/0.12 |
| whole | 2 | clock | 1232.98/1786.17 | 141.58/190.00 | 1232.90/1786.08 | 141.52/189.83 | 0.12/0.12 | 0.08/0.12 |
| whole | 2 | appearance | 1376.83/1973.25 | 198.81/240.62 | 1376.73/1973.08 | 198.73/240.50 | 0.12/0.17 | 0.08/0.12 |
| whole | 2 | reference | 1571.02/1961.38 | 200.04/244.38 | 1570.90/1961.29 | 199.96/244.33 | 0.10/0.17 | 0.08/0.12 |
| local | 1 | clock | 288.33/342.42 | 62.73/72.67 | 288.25/342.29 | 62.62/72.54 | 0.08/0.12 | 0.08/0.12 |
| local | 1 | appearance | 293.46/318.96 | 77.75/84.29 | 293.42/318.92 | 77.65/84.25 | 0.04/0.08 | 0.08/0.12 |
| local | 1 | reference | 289.92/331.33 | 67.75/84.96 | 289.83/331.29 | 67.71/84.88 | 0.04/0.08 | 0.08/0.17 |
| local | 2 | clock | 617.25/1091.38 | 116.12/176.71 | 617.12/1091.25 | 116.04/176.58 | 0.10/0.17 | 0.08/0.12 |
| local | 2 | appearance | 544.69/1087.04 | 118.90/173.50 | 544.56/1087.00 | 118.85/173.42 | 0.08/0.17 | 0.08/0.12 |
| local | 2 | reference | 577.06/948.96 | 118.71/182.83 | 576.96/948.83 | 118.69/182.71 | 0.12/0.17 | 0.08/0.12 |
| remote | 1 | clock | 396.75/490.75 | 124.88/141.50 | 297.12/393.42 | 67.65/72.17 | 89.83/103.46 | 58.23/73.75 |
| remote | 1 | appearance | 387.88/418.58 | 134.27/161.46 | 301.88/321.21 | 75.21/90.29 | 87.33/101.33 | 60.19/75.58 |
| remote | 1 | reference | 393.21/437.04 | 140.31/162.08 | 303.38/337.12 | 79.94/88.46 | 84.21/101.42 | 62.79/76.38 |
| remote | 2 | clock | 505.19/659.92 | 239.04/347.58 | 222.44/317.96 | 82.81/143.17 | 303.98/535.42 | 156.54/228.21 |
| remote | 2 | appearance | 555.54/712.29 | 246.42/373.21 | 243.54/356.42 | 88.98/157.67 | 329.29/562.00 | 155.98/234.62 |
| remote | 2 | reference | 554.81/686.46 | 245.42/374.96 | 248.85/328.42 | 88.75/153.54 | 341.73/529.62 | 159.60/248.50 |

## What would change the choice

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
