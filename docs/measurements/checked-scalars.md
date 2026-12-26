# 2026-12-26, reading checked G constants, bytes and latency

**Try the in-process reader in the next editing experiment.** For one
Clock reader it added 308,656 linked bytes to a tiny caller and took
63 µs at the median for a warm edit. A supplied cell kept the caller
small but added a second binary, startup and a round trip. With two
copies of the same caller, sharing one checker saved 245,760 resident
bytes over local checking and roughly doubled median warm latency.
The smaller binary still needs substantial temporary space.

This measures the frontend trial in [A9](../lang_plan.md#reading-checked-constants-as-data)
and [N8.3](../native_compiler_plan.md#n83-check-types-specialize-and-derive-requirements).
[Harness and exact inputs](../../tools/checked-scalars/README.md).
Garden at `9e0bc5035`, Apple M4 Pro Mac mini, macOS 27.0.1, 16 KiB host
pages, Virtualization.framework, four vCPUs, 2,048 MiB, Garden Linux
7.3.3 with 4 KiB pages, EL0 processes, no nesting. Incognito store.
The timing run started and ended at one-minute host loads of 34.06
and 34.13 on 14 logical CPUs. One VM per placement, in table order.
The shared host was busy. Treat timing differences cautiously. No Pi, Home, storage or UI timing.

## What links

Each row counts flat binary bytes and the `fn sys.compiler.*` entries
in the G check traversal, including specializations. Stacks are static
G data stack slots. The peer driver and init are outside the comparison.

| Program | Binary bytes | Compiler entries | Stacks |
|---|---:|---:|---:|
| Tiny caller with an empty result | 79,196 | 0 | 3 |
| Whole in the caller | 1,072,548 | 639 | 61 |
| Local in the caller | 387,852 | 231 | 33 |
| Supplied cell's caller | 85,532 | 0 | 3 |
| Supplied checker | 380,620 | 231 | 33 |

The two supplied binaries total 466,152 bytes. The driver pins both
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
passes. They still reach all 63 parser entries, 37 instance entries,
33 type entries, 25 unit entries, 20 fold entries, 16 lexer entries,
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
`2.5step` with `const step int = 3`. The small walk now does both.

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
| Empty | 217,088 | 376,832 | 77,824 |
| Whole | 2,744,320 | 4,435,968 | 1,069,056 |
| Local | 1,085,440 | 1,802,240 | 385,024 |
| Supplied, checker included | 1,339,392 | 1,556,480 | 81,920 + 376,832 |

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
| Empty | 353.71/632.71 | 603.25/931.79 |
| Whole | 423.54/505.29 | 748.79/839.33 |
| Local | 341.79/397.08 | 567.88/676.88 |
| Supplied | 595.00/1235.21 | 784.29/1660.50 |

Per document, 21 fresh groups, one first read and ten subsequent edits
alternating the original and changed bytes. Change −8 to −7 or ACCENT
from 0x2F6FD0 to 0xFF0000. Reference is Appearance with HIGHLIGHT set
to ACCENT. Alternate one and two callers. Cold means the first request
in each new caller. In the supplied pair one request reaches a fresh
checker and the other waits for that same checker. Both are included.
Of the 21 cold and 210 warm pairs per document per placement, all
overlapped at the callers except one warm Whole pair for Clock. Keep
that pair in the sample. Paired rows pool 42 cold and 420 warm caller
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
| whole | 1 | clock | 872.46/1196.38 | 100.79/142.71 | 872.33/1196.21 | 100.69/142.50 | 0.17/0.33 | 0.08/0.29 |
| whole | 1 | appearance | 857.96/1105.96 | 156.94/207.62 | 857.83/1105.71 | 156.92/207.50 | 0.21/0.42 | 0.08/0.29 |
| whole | 1 | reference | 848.96/1052.08 | 157.42/201.42 | 848.62/1051.79 | 157.31/201.29 | 0.12/0.33 | 0.08/0.25 |
| whole | 2 | clock | 1505.77/2478.29 | 193.06/320.17 | 1505.54/2478.17 | 192.96/319.96 | 0.25/0.38 | 0.12/0.33 |
| whole | 2 | appearance | 1905.17/2501.71 | 250.79/356.88 | 1904.88/2501.46 | 250.71/356.29 | 0.29/0.46 | 0.12/0.38 |
| whole | 2 | reference | 1869.54/2270.54 | 250.17/353.21 | 1869.40/2270.29 | 250.04/353.21 | 0.29/0.54 | 0.12/0.33 |
| local | 1 | clock | 374.42/448.67 | 62.77/80.33 | 374.38/448.42 | 62.71/80.25 | 0.04/0.17 | 0.08/0.12 |
| local | 1 | appearance | 388.50/426.62 | 71.31/98.12 | 388.46/426.58 | 71.21/98.00 | 0.04/0.12 | 0.08/0.12 |
| local | 1 | reference | 385.04/427.83 | 70.46/96.00 | 385.00/427.67 | 70.40/95.92 | 0.04/0.17 | 0.04/0.12 |
| local | 2 | clock | 742.83/1253.46 | 130.29/204.38 | 742.69/1253.08 | 130.21/204.12 | 0.15/0.33 | 0.08/0.25 |
| local | 2 | appearance | 737.10/1065.92 | 137.71/203.46 | 736.94/1065.67 | 137.56/203.38 | 0.12/0.25 | 0.08/0.25 |
| local | 2 | reference | 708.60/993.75 | 134.83/195.08 | 708.50/993.58 | 134.75/195.00 | 0.12/0.21 | 0.08/0.21 |
| remote | 1 | clock | 450.04/509.50 | 122.25/145.54 | 371.17/385.21 | 64.38/72.33 | 80.58/110.79 | 58.88/76.29 |
| remote | 1 | appearance | 455.21/489.21 | 137.25/160.92 | 374.00/397.12 | 78.23/88.71 | 82.38/92.71 | 59.98/75.21 |
| remote | 1 | reference | 461.58/485.17 | 138.02/162.54 | 379.88/399.25 | 79.23/90.46 | 82.67/86.71 | 60.06/78.21 |
| remote | 2 | clock | 616.60/910.38 | 241.50/397.00 | 287.17/415.29 | 83.81/157.25 | 340.29/619.71 | 157.42/249.29 |
| remote | 2 | appearance | 620.92/771.46 | 259.96/414.21 | 302.12/419.75 | 89.08/180.54 | 359.73/600.42 | 174.25/251.29 |
| remote | 2 | reference | 633.12/784.71 | 262.00/404.04 | 301.29/436.75 | 88.79/167.25 | 356.23/620.62 | 169.98/240.83 |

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
